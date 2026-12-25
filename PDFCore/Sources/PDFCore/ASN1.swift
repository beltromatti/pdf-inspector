import Foundation
import Security

/// ASN.1 node (DER, tolerating indefinite-length BER).
struct ASN1 {
    var tag: UInt8
    /// Full encoding, header included.
    var full: Data
    var content: Data
    private var indefinite = false

    init?(_ d: Data) {
        var i = 0
        guard let n = ASN1.read([UInt8](d), &i, d.count, 0) else { return nil }
        self = n
    }
    private init(tag: UInt8, full: Data, content: Data) {
        self.tag = tag
        self.full = full
        self.content = content
    }

    private static func read(_ b: [UInt8], _ i: inout Int, _ end: Int, _ depth: Int) -> ASN1? {
        guard depth < 64, i + 2 <= end else { return nil }
        let start = i
        let tag = b[i]
        i += 1
        if tag & 0x1F == 0x1F {
            while i < end, b[i] & 0x80 != 0 { i += 1 }
            i += 1
            guard i < end else { return nil }
        }
        var len = Int(b[i])
        i += 1
        if len == 0x80 {
            let c = i
            while i + 2 <= end, !(b[i] == 0 && b[i + 1] == 0) { guard read(b, &i, end, depth + 1) != nil else { return nil } }
            guard i + 2 <= end else { return nil }
            let content = Data(b[c..<i])
            i += 2
            return ASN1(tag: tag, full: Data(b[start..<i]), content: content)
        }
        if len > 0x80 {
            let n = len & 0x7F
            guard n <= 5, i + n <= end else { return nil }
            len = 0
            for _ in 0..<n {
                len = len << 8 | Int(b[i])
                i += 1
            }
        }
        guard i + len <= end else { return nil }
        defer { i += len }
        return ASN1(tag: tag, full: Data(b[start..<(i + len)]), content: Data(b[i..<(i + len)]))
    }

    var children: [ASN1] {
        let b = [UInt8](content)
        var i = 0
        var out: [ASN1] = []
        while i < b.count, let n = ASN1.read(b, &i, b.count, 0) { out.append(n) }
        return out
    }
    subscript(_ i: Int) -> ASN1? {
        let c = children
        return i < c.count ? c[i] : nil
    }

    var oid: String? {
        guard tag == 0x06, !content.isEmpty else { return nil }
        var out: [String] = []
        var v = 0
        var first = true
        for b in content {
            v = v << 7 | Int(b & 0x7F)
            if b & 0x80 == 0 {
                if first {
                    let a = min(v / 40, 2)
                    out = [String(a), String(v - a * 40)]
                    first = false
                } else {
                    out.append(String(v))
                }
                v = 0
            }
        }
        return out.joined(separator: ".")
    }
    var int: Int? {
        guard tag == 0x02 || tag == 0x0A, content.count <= 8 else { return nil }
        return content.reduce(content.first.map { $0 & 0x80 != 0 ? -1 : 0 } ?? 0) { $0 << 8 | Int($1) }
    }
    var bool: Bool { tag == 0x01 && content.first != 0 }
    /// Octets, joining fragmented BER encodings.
    var octets: Data { tag & 0x20 != 0 ? children.reduce(Data()) { $0 + $1.octets } : content }
    var bits: Data { content.dropFirst().sub(0, content.count) }
    var string: String? {
        switch tag {
        case 0x1E:
            let b = [UInt8](content)
            return String(
                decoding: stride(from: 0, to: b.count - 1, by: 2).map { UInt16(b[$0]) << 8 | UInt16(b[$0 + 1]) }, as: UTF16.self)
        case 0x14: return String(data: content, encoding: .isoLatin1)
        default: return String(data: content, encoding: .utf8) ?? String(data: content, encoding: .isoLatin1)
        }
    }
    var time: Date? {
        guard tag == 0x17 || tag == 0x18, var s = String(data: content, encoding: .ascii) else { return nil }
        if tag == 0x17, let y = Int(s.prefix(2)) { s = (y < 50 ? "20" : "19") + s }
        let digits = s.prefix { $0.isNumber }
        return PDFDate("D:" + digits + (s.contains("+") || s.contains("-") ? String(s.drop { $0 != "+" && $0 != "-" }) : "Z"))?
            .date
    }

    // MARK: Encoding

    static func tlv(_ tag: UInt8, _ c: Data) -> Data {
        var d = Data([tag])
        if c.count < 0x80 {
            d.append(UInt8(c.count))
        } else {
            var n = c.count
            var l: [UInt8] = []
            while n > 0 {
                l.insert(UInt8(n & 0xFF), at: 0)
                n >>= 8
            }
            d.append(0x80 | UInt8(l.count))
            d.append(contentsOf: l)
        }
        return d + c
    }
    static func seq(_ p: Data...) -> Data { tlv(0x30, p.reduce(Data(), +)) }
    static func seq(_ p: [Data]) -> Data { tlv(0x30, p.reduce(Data(), +)) }
    /// SET OF in canonical DER order.
    static func set(_ p: [Data]) -> Data { tlv(0x31, p.sorted { $0.lexicographicallyPrecedes($1) }.reduce(Data(), +)) }
    static func oid(_ s: String) -> Data {
        let p = s.split(separator: ".").map { Int($0)! }
        var d = Data()
        for v in [p[0] * 40 + p[1]] + p[2...] {
            var b = [UInt8(v & 0x7F)]
            var x = v >> 7
            while x > 0 {
                b.insert(UInt8(x & 0x7F) | 0x80, at: 0)
                x >>= 7
            }
            d.append(contentsOf: b)
        }
        return tlv(0x06, d)
    }
    static func int(_ v: Int) -> Data { uint(Data(withUnsafeBytes(of: v.bigEndian) { Array($0) })) }
    static func uint(_ magnitude: Data) -> Data {
        var b = Array(magnitude.drop { $0 == 0 })
        if b.isEmpty { b = [0] }
        if b[0] & 0x80 != 0 { b.insert(0, at: 0) }
        return tlv(0x02, Data(b))
    }
    static func octet(_ d: Data) -> Data { tlv(0x04, d) }
    static func bitString(_ d: Data, unused: UInt8 = 0) -> Data { tlv(0x03, Data([unused]) + d) }
    static func utf8(_ s: String) -> Data { tlv(0x0C, Data(s.utf8)) }
    static let null = Data([0x05, 0x00])
    static let yes = Data([0x01, 0x01, 0xFF])
    static func ctx(_ n: UInt8, _ c: Data, constructed: Bool = true) -> Data { tlv(0x80 | (constructed ? 0x20 : 0) | n, c) }
    static func time(_ d: Date) -> Data {
        let s = String(PDFDate(d, offset: 0).pdfString.dropFirst(2))
        let y = Int(s.prefix(4))!
        return y < 2050 ? tlv(0x17, Data(s.dropFirst(2).utf8)) : tlv(0x18, Data(s.utf8))
    }
}

public enum HashAlgorithm: String, Sendable, CaseIterable, Identifiable {
    case sha1 = "SHA-1"
    case sha256 = "SHA-256"
    case sha384 = "SHA-384"
    case sha512 = "SHA-512"
    case md5 = "MD5"
    public var id: String { rawValue }
    public static let forSigning: [HashAlgorithm] = [.sha256, .sha384, .sha512]
    public var isWeak: Bool { self == .sha1 || self == .md5 }

    var oid: String {
        switch self {
        case .sha1: "1.3.14.3.2.26"
        case .sha256: "2.16.840.1.101.3.4.2.1"
        case .sha384: "2.16.840.1.101.3.4.2.2"
        case .sha512: "2.16.840.1.101.3.4.2.3"
        case .md5: "1.2.840.113549.2.5"
        }
    }
    init?(oid: String?) {
        guard let m = Self.allCases.first(where: { $0.oid == oid }) else { return nil }
        self = m
    }

    public func digest(_ d: Data) -> Data {
        switch self {
        case .sha1: Hash.sha1(d)
        case .sha256: Hash.sha256(d)
        case .sha384: Hash.sha384(d)
        case .sha512: Hash.sha512(d)
        case .md5: Hash.md5(d)
        }
    }
    var identifier: Data { ASN1.seq(ASN1.oid(oid), ASN1.null) }

    enum Scheme { case pkcs1, pss, ecdsa }
    func secAlgorithm(_ s: Scheme) -> SecKeyAlgorithm? {
        switch (s, self) {
        case (.pkcs1, .sha1): .rsaSignatureDigestPKCS1v15SHA1
        case (.pkcs1, .sha256): .rsaSignatureDigestPKCS1v15SHA256
        case (.pkcs1, .sha384): .rsaSignatureDigestPKCS1v15SHA384
        case (.pkcs1, .sha512): .rsaSignatureDigestPKCS1v15SHA512
        case (.pss, .sha1): .rsaSignatureDigestPSSSHA1
        case (.pss, .sha256): .rsaSignatureDigestPSSSHA256
        case (.pss, .sha384): .rsaSignatureDigestPSSSHA384
        case (.pss, .sha512): .rsaSignatureDigestPSSSHA512
        case (.ecdsa, .sha1): .ecdsaSignatureDigestX962SHA1
        case (.ecdsa, .sha256): .ecdsaSignatureDigestX962SHA256
        case (.ecdsa, .sha384): .ecdsaSignatureDigestX962SHA384
        case (.ecdsa, .sha512): .ecdsaSignatureDigestX962SHA512
        default: nil
        }
    }
}

enum SignatureAlgorithm {
    /// Scheme and hash declared by a signature AlgorithmIdentifier.
    static func parse(_ a: ASN1?, fallback: HashAlgorithm?) -> (HashAlgorithm.Scheme, HashAlgorithm)? {
        guard let oid = a?[0]?.oid else { return nil }
        let table: [String: (HashAlgorithm.Scheme, HashAlgorithm)] = [
            "1.2.840.113549.1.1.5": (.pkcs1, .sha1), "1.2.840.113549.1.1.11": (.pkcs1, .sha256),
            "1.2.840.113549.1.1.12": (.pkcs1, .sha384), "1.2.840.113549.1.1.13": (.pkcs1, .sha512),
            "1.2.840.10045.4.1": (.ecdsa, .sha1), "1.2.840.10045.4.3.2": (.ecdsa, .sha256),
            "1.2.840.10045.4.3.3": (.ecdsa, .sha384), "1.2.840.10045.4.3.4": (.ecdsa, .sha512),
        ]
        if let t = table[oid] { return t }
        switch oid {
        case "1.2.840.113549.1.1.1": return fallback.map { (.pkcs1, $0) }
        case "1.2.840.10045.2.1": return fallback.map { (.ecdsa, $0) }
        case "1.2.840.113549.1.1.10":
            let h = a?[1]?.children.first { $0.tag == 0xA0 }?[0]?[0]?.oid
            return (HashAlgorithm(oid: h) ?? (h == nil ? .sha1 : nil) ?? fallback).map { (.pss, $0) }
        default: return nil
        }
    }

    static func verify(_ key: SecKey, _ alg: (HashAlgorithm.Scheme, HashAlgorithm), digest: Data, signature: Data) -> Bool {
        guard let s = alg.1.secAlgorithm(alg.0) else { return false }
        return SecKeyVerifySignature(key, s, digest as CFData, signature as CFData, nil)
    }
}
