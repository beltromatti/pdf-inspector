import CommonCrypto
import Foundation

enum Hash {
    static func md5(_ d: Data) -> Data { run(d, Int(CC_MD5_DIGEST_LENGTH)) { CC_MD5($0, $1, $2) } }
    static func sha1(_ d: Data) -> Data { run(d, Int(CC_SHA1_DIGEST_LENGTH)) { CC_SHA1($0, $1, $2) } }
    static func sha256(_ d: Data) -> Data { run(d, Int(CC_SHA256_DIGEST_LENGTH)) { CC_SHA256($0, $1, $2) } }
    static func sha384(_ d: Data) -> Data { run(d, Int(CC_SHA384_DIGEST_LENGTH)) { CC_SHA384($0, $1, $2) } }
    static func sha512(_ d: Data) -> Data { run(d, Int(CC_SHA512_DIGEST_LENGTH)) { CC_SHA512($0, $1, $2) } }

    private static func run(
        _ d: Data, _ n: Int,
        _ f: (UnsafeRawPointer?, CC_LONG, UnsafeMutablePointer<UInt8>?) -> UnsafeMutablePointer<UInt8>?
    ) -> Data {
        var out = [UInt8](repeating: 0, count: n)
        d.withUnsafeBytes { _ = f($0.baseAddress, CC_LONG(d.count), &out) }
        return Data(out)
    }
}

enum Cipher {
    static func crypt(_ op: Int, _ alg: Int, _ opts: Int, key: Data, iv: Data?, _ d: Data) -> Data? {
        var out = [UInt8](repeating: 0, count: d.count + 32)
        var n = 0
        let st = key.withUnsafeBytes { k in
            d.withUnsafeBytes { i in
                (iv ?? Data(count: 16)).withUnsafeBytes { v in
                    CCCrypt(
                        CCOperation(op), CCAlgorithm(alg), CCOptions(opts), k.baseAddress, key.count,
                        v.baseAddress, i.baseAddress, d.count, &out, out.count, &n)
                }
            }
        }
        return st == kCCSuccess ? Data(out[0..<n]) : nil
    }
    static func rc4(_ key: Data, _ d: Data) -> Data {
        d.isEmpty ? d : crypt(kCCEncrypt, kCCAlgorithmRC4, 0, key: key, iv: nil, d) ?? d
    }
    static func aesCBC(encrypt: Bool, key: Data, iv: Data, padding: Bool, _ d: Data) -> Data? {
        crypt(encrypt ? kCCEncrypt : kCCDecrypt, kCCAlgorithmAES, padding ? kCCOptionPKCS7Padding : 0, key: key, iv: iv, d)
    }
    static func random(_ n: Int) -> Data {
        var b = [UInt8](repeating: 0, count: n)
        _ = CCRandomGenerateBytes(&b, n)
        return Data(b)
    }
}

/// User permissions (bits of `/P`).
public struct PDFPermissions: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let print = PDFPermissions(rawValue: 1 << 2)
    public static let modify = PDFPermissions(rawValue: 1 << 3)
    public static let copy = PDFPermissions(rawValue: 1 << 4)
    public static let annotate = PDFPermissions(rawValue: 1 << 5)
    public static let fillForms = PDFPermissions(rawValue: 1 << 8)
    public static let accessibility = PDFPermissions(rawValue: 1 << 9)
    public static let assemble = PDFPermissions(rawValue: 1 << 10)
    public static let printHighQuality = PDFPermissions(rawValue: 1 << 11)
    public static let all: PDFPermissions = [
        .print, .modify, .copy, .annotate, .fillForms, .accessibility, .assemble, .printHighQuality,
    ]

    /// Signed 32-bit value. Reserved bits must be 1.
    var pValue: Int { Int(Int32(bitPattern: 0xFFFF_F0C0 | UInt32(rawValue & PDFPermissions.all.rawValue))) }
    init(p: Int) { self.init(rawValue: Int(UInt32(truncatingIfNeeded: p)) & PDFPermissions.all.rawValue) }
}

public enum EncryptionAlgorithm: String, Sendable, CaseIterable, Identifiable {
    case rc4_40, rc4_128, aes128, aes256
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .rc4_40: L("40-bit RC4")
        case .rc4_128: L("128-bit RC4")
        case .aes128: L("128-bit AES")
        case .aes256: L("256-bit AES")
        }
    }
    public var isWeak: Bool { self == .rc4_40 || self == .rc4_128 }
}

/// Standard security handler, revisions 2 to 6.
final class SecurityHandler: @unchecked Sendable {
    enum Method { case none, rc4, aes128, aes256 }

    let key: Data
    let dict: PDFDict
    let stringMethod: Method, streamMethod: Method
    let encryptMetadata: Bool
    let permissions: PDFPermissions
    let algorithm: EncryptionAlgorithm
    let openedAsOwner: Bool

    private init(
        key: Data, dict: PDFDict, str: Method, stm: Method, encMeta: Bool, perms: PDFPermissions,
        alg: EncryptionAlgorithm, owner: Bool
    ) {
        self.key = key
        self.dict = dict
        stringMethod = str
        streamMethod = stm
        encryptMetadata = encMeta
        permissions = perms
        algorithm = alg
        openedAsOwner = owner
    }

    private static let pad = Data([
        0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
        0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
    ])

    private static func padded(_ pw: String) -> Data {
        let b = pw.data(using: .isoLatin1) ?? Data(pw.utf8)
        return (b + pad).prefix(32)
    }
    private static func utf8Password(_ pw: String) -> Data {
        Data(pw.precomposedStringWithCompatibilityMapping.utf8.prefix(127))
    }

    // MARK: Opening

    static func open(dict e: PDFDict, id0: Data, password: String) throws -> SecurityHandler {
        guard e["Filter"]?.nameValue == "Standard" else {
            throw PDFError.unsupportedEncryption(e["Filter"]?.nameValue ?? L("unknown"))
        }
        let v = e["V"]?.intValue ?? 0
        let r = e["R"]?.intValue ?? 2
        guard let o = e["O"]?.stringData, let u = e["U"]?.stringData, let p = e["P"]?.intValue else {
            throw PDFError.damaged(L("incomplete encryption dictionary"))
        }
        var bits = e["Length"]?.intValue ?? 40
        if bits < 40 { bits *= 8 }
        let encMeta = e["EncryptMetadata"]?.boolValue ?? true
        var str = Method.rc4
        var stm = Method.rc4
        var alg: EncryptionAlgorithm = bits > 40 ? .rc4_128 : .rc4_40
        if v >= 4 {
            let cf = e["CF"]?.dictValue
            func method(_ n: String?) -> Method {
                guard let n, n != "Identity", let f = cf?[n]?.dictValue else { return .none }
                switch f["CFM"]?.nameValue {
                case "V2": return .rc4
                case "AESV2": return .aes128
                case "AESV3": return .aes256
                default: return .none
                }
            }
            str = method(e["StrF"]?.nameValue)
            stm = method(e["StmF"]?.nameValue)
            bits = v >= 5 ? 256 : 128
            alg = [str, stm].contains(.aes256) ? .aes256 : [str, stm].contains(.aes128) ? .aes128 : .rc4_128
        } else if v == 1 {
            bits = 40
            alg = .rc4_40
        }
        guard (1...5).contains(v), v != 3, (2...6).contains(r) else { throw PDFError.unsupportedEncryption("V\(v) R\(r)") }
        let perms = PDFPermissions(p: p)
        func make(_ k: Data, owner: Bool) -> SecurityHandler {
            SecurityHandler(key: k, dict: e, str: str, stm: stm, encMeta: encMeta, perms: perms, alg: alg, owner: owner)
        }

        if r >= 5 {
            guard o.count >= 48, u.count >= 48, let oe = e["OE"]?.stringData, let ue = e["UE"]?.stringData else {
                throw PDFError.damaged(L("incomplete encryption dictionary"))
            }
            let pw = utf8Password(password)
            let h: (Data, Data, Data) -> Data = { r == 5 ? Hash.sha256($0 + $1 + $2) : hash2B($0, $1, $2) }
            let u48 = u.sub(0, 48)
            if h(pw, o.sub(32, 40), u48) == o.sub(0, 32) {
                let ik = h(pw, o.sub(40, 48), u48)
                if let k = Cipher.aesCBC(encrypt: false, key: ik, iv: Data(count: 16), padding: false, oe.prefix(32)) {
                    return make(k, owner: true)
                }
            }
            if h(pw, u.sub(32, 40), Data()) == u.sub(0, 32) {
                let ik = h(pw, u.sub(40, 48), Data())
                if let k = Cipher.aesCBC(encrypt: false, key: ik, iv: Data(count: 16), padding: false, ue.prefix(32)) {
                    return make(k, owner: false)
                }
            }
            throw PDFError.passwordRequired
        }

        let n = bits / 8
        func check(_ padPw: Data) -> Data? {
            let k = legacyKey(padPw, o: o, p: p, id0: id0, r: r, n: n, encMeta: encMeta)
            let uu = legacyU(k, id0: id0, r: r)
            return (r == 2 ? uu == u.prefix(32) : uu.prefix(16) == u.prefix(16)) ? k : nil
        }
        // The owner password recovers the user password
        let ok = legacyOwnerKey(padded(password), r: r, n: n)
        var up = Data(o.prefix(32))
        if r == 2 {
            up = Cipher.rc4(ok, up)
        } else {
            for i in (0..<20).reversed() { up = Cipher.rc4(Data(ok.map { $0 ^ UInt8(i) }), up) }
        }
        if !password.isEmpty, let k = check(up) { return make(k, owner: true) }
        if let k = check(padded(password)) { return make(k, owner: false) }
        throw PDFError.passwordRequired
    }

    private static func legacyOwnerKey(_ pw: Data, r: Int, n: Int) -> Data {
        var h = Hash.md5(pw)
        if r >= 3 { for _ in 0..<50 { h = Hash.md5(h) } }
        return h.prefix(n)
    }
    private static func legacyKey(_ pw: Data, o: Data, p: Int, id0: Data, r: Int, n: Int, encMeta: Bool) -> Data {
        var d = pw + o.prefix(32)
        let pv = UInt32(truncatingIfNeeded: p)
        for s in [0, 8, 16, 24] { d.append(UInt8(truncatingIfNeeded: pv >> UInt32(s))) }
        d.append(id0)
        if r >= 4, !encMeta { d.append(contentsOf: [0xFF, 0xFF, 0xFF, 0xFF]) }
        var h = Hash.md5(d)
        if r >= 3 { for _ in 0..<50 { h = Hash.md5(h.prefix(n)) } }
        return Data(h.prefix(n))
    }
    private static func legacyU(_ k: Data, id0: Data, r: Int) -> Data {
        if r == 2 { return Cipher.rc4(k, pad) }
        var x = Cipher.rc4(k, Hash.md5(pad + id0))
        for i in 1..<20 { x = Cipher.rc4(Data(k.map { $0 ^ UInt8(i) }), x) }
        return x + Data(count: 16)
    }

    /// Algorithm 2.B from ISO 32000-2.
    private static func hash2B(_ pw: Data, _ salt: Data, _ udata: Data) -> Data {
        var k = Hash.sha256(pw + salt + udata)
        var i = 0
        while true {
            let unit = pw + k + udata
            var k1 = Data(capacity: unit.count * 64)
            for _ in 0..<64 { k1.append(unit) }
            guard let e = Cipher.aesCBC(encrypt: true, key: k.sub(0, 16), iv: k.sub(16, 32), padding: false, k1) else { return k }
            let m = e.prefix(16).reduce(0) { ($0 + Int($1)) % 3 }
            k = m == 0 ? Hash.sha256(e) : m == 1 ? Hash.sha384(e) : Hash.sha512(e)
            i += 1
            if i >= 64, Int(e.last!) <= i - 32 { break }
        }
        return k.sub(0, 32)
    }

    // MARK: Creation

    static func create(
        algorithm: EncryptionAlgorithm, user: String, owner: String, permissions: PDFPermissions,
        encryptMetadata: Bool, id0: Data
    ) -> SecurityHandler {
        let owner = owner.isEmpty ? Cipher.random(16).hexString : owner
        let p = permissions.pValue
        if algorithm == .aes256 {
            let key = Cipher.random(32)
            let zero = Data(count: 16)
            let up = utf8Password(user)
            let op = utf8Password(owner)
            let us = Cipher.random(16)
            let os = Cipher.random(16)
            let u = hash2B(up, us.sub(0, 8), Data()) + us
            let ue = Cipher.aesCBC(encrypt: true, key: hash2B(up, us.sub(8, 16), Data()), iv: zero, padding: false, key)!
            let o = hash2B(op, os.sub(0, 8), u) + os
            let oe = Cipher.aesCBC(encrypt: true, key: hash2B(op, os.sub(8, 16), u), iv: zero, padding: false, key)!
            var pr = Data()
            for s in [0, 8, 16, 24] { pr.append(UInt8(truncatingIfNeeded: UInt32(truncatingIfNeeded: p) >> UInt32(s))) }
            pr.append(contentsOf: [0xFF, 0xFF, 0xFF, 0xFF, encryptMetadata ? 0x54 : 0x46, 0x61, 0x64, 0x62])
            pr.append(Cipher.random(4))
            let perms = Cipher.crypt(kCCEncrypt, kCCAlgorithmAES, kCCOptionECBMode, key: key, iv: nil, pr)!
            let d: PDFDict = [
                "Filter": .name("Standard"), "V": .int(5), "R": .int(6), "Length": .int(256),
                "CF": .dict(["StdCF": .dict(["CFM": .name("AESV3"), "AuthEvent": .name("DocOpen"), "Length": .int(32)])]),
                "StmF": .name("StdCF"), "StrF": .name("StdCF"),
                "O": .string(o, hex: true), "U": .string(u, hex: true), "OE": .string(oe, hex: true),
                "UE": .string(ue, hex: true),
                "P": .int(p), "Perms": .string(perms, hex: true), "EncryptMetadata": .bool(encryptMetadata),
            ]
            return SecurityHandler(
                key: key, dict: d, str: .aes256, stm: .aes256, encMeta: encryptMetadata,
                perms: permissions, alg: .aes256, owner: true)
        }
        let (r, n): (Int, Int) =
            switch algorithm {
            case .rc4_40: (2, 5)
            case .rc4_128: (3, 16)
            default: (4, 16)
            }
        let ok = legacyOwnerKey(padded(owner), r: r, n: n)
        var o = Cipher.rc4(ok, padded(user))
        if r >= 3 { for i in 1..<20 { o = Cipher.rc4(Data(ok.map { $0 ^ UInt8(i) }), o) } }
        let encMeta = r < 4 || encryptMetadata
        let key = legacyKey(padded(user), o: o, p: p, id0: id0, r: r, n: n, encMeta: encMeta)
        var d: PDFDict = [
            "Filter": .name("Standard"), "V": .int(r == 2 ? 1 : r == 3 ? 2 : 4), "R": .int(r), "Length": .int(n * 8),
            "O": .string(o, hex: true), "U": .string(legacyU(key, id0: id0, r: r), hex: true), "P": .int(p),
        ]
        if r == 4 {
            d["CF"] = .dict(["StdCF": .dict(["CFM": .name("AESV2"), "AuthEvent": .name("DocOpen"), "Length": .int(16)])])
            d["StmF"] = .name("StdCF")
            d["StrF"] = .name("StdCF")
            if !encMeta { d["EncryptMetadata"] = .bool(false) }
        }
        let m: Method = r == 4 ? .aes128 : .rc4
        return SecurityHandler(
            key: key, dict: d, str: m, stm: m, encMeta: encMeta, perms: permissions, alg: algorithm, owner: true)
    }

    // MARK: Data

    private func objectKey(_ ref: ObjRef, aes: Bool) -> Data {
        var d = key
        d.append(contentsOf: [
            UInt8(ref.num & 0xFF), UInt8(ref.num >> 8 & 0xFF), UInt8(ref.num >> 16 & 0xFF),
            UInt8(ref.gen & 0xFF), UInt8(ref.gen >> 8 & 0xFF),
        ])
        if aes { d.append(contentsOf: [0x73, 0x41, 0x6C, 0x54]) }
        return Hash.md5(d).prefix(min(key.count + 5, 16))
    }

    func apply(_ d: Data, ref: ObjRef, method: Method, encrypt: Bool) -> Data {
        switch method {
        case .none: return d
        case .rc4: return Cipher.rc4(objectKey(ref, aes: false), d)
        case .aes128, .aes256:
            let k = method == .aes256 ? key : objectKey(ref, aes: true)
            if encrypt {
                let iv = Cipher.random(16)
                return iv + (Cipher.aesCBC(encrypt: true, key: k, iv: iv, padding: true, d) ?? Data())
            }
            guard d.count >= 32 else { return Data() }
            let iv = Data(d.prefix(16))
            let body = d.dropFirst(16)
            let whole = body.prefix(body.count / 16 * 16)
            return Cipher.aesCBC(encrypt: false, key: k, iv: iv, padding: true, Data(whole))
                ?? Cipher.aesCBC(encrypt: false, key: k, iv: iv, padding: false, Data(whole)) ?? Data()
        }
    }

    func shouldEncryptStream(_ d: PDFDict) -> Bool {
        if d["Type"]?.nameValue == "XRef" { return false }
        if d["Type"]?.nameValue == "Metadata", !encryptMetadata { return false }
        switch d["Filter"] {
        case .name("Crypt")?: return false
        case .array(let a)? where a.first == .name("Crypt"): return false
        default: return true
        }
    }

    func decrypt(_ o: PDFObject, ref: ObjRef) -> PDFObject {
        switch o {
        case .string(let d, let hex): return .string(apply(d, ref: ref, method: stringMethod, encrypt: false), hex: hex)
        case .array(let a): return .array(a.map { decrypt($0, ref: ref) })
        case .dict(let d): return .dict(decryptDict(d, ref: ref))
        case .stream(let s):
            let raw = shouldEncryptStream(s.dict) ? apply(s.raw, ref: ref, method: streamMethod, encrypt: false) : s.raw
            return .stream(PDFStream(dict: decryptDict(s.dict, ref: ref), raw: raw))
        default: return o
        }
    }

    private func decryptDict(_ d: PDFDict, ref: ObjRef) -> PDFDict {
        let isSig = d["ByteRange"] != nil
        return PDFDict(d.pairs.map { k, v in (k, isSig && k == "Contents" ? v : decrypt(v, ref: ref)) })
    }
}

extension Data {
    /// Subrange with relative indices, copied so that startIndex is 0.
    func sub(_ a: Int, _ b: Int) -> Data {
        let lo = Swift.max(0, Swift.min(a, count))
        let hi = Swift.max(lo, Swift.min(b, count))
        return Data(self[(startIndex + lo)..<(startIndex + hi)])
    }
}
