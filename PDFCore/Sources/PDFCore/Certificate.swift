import Foundation
import Security

public struct Certificate: Identifiable, Hashable, @unchecked Sendable {
    public struct NamePart: Hashable, Sendable { public var label: String, value: String, oid: String }

    public let der: Data
    public let subject: [NamePart], issuer: [NamePart]
    public let serial: String
    public let notBefore: Date, notAfter: Date
    public let keyDescription: String
    public let signatureAlgorithm: String
    public private(set) var isCA = false
    public private(set) var keyUsage: [String] = []
    public private(set) var extendedUsage: [String] = []
    public private(set) var emails: [String] = []
    public private(set) var policies: [String] = []
    /// eIDAS statements found in the certificate.
    public private(set) var isQualified = false
    public private(set) var usesSecureDevice = false
    public private(set) var isSeal = false
    public private(set) var ocspURL: URL?
    public private(set) var issuerURL: URL?
    public private(set) var crlURLs: [URL] = []
    let subjectDER: Data, issuerDER: Data, serialDER: Data, spki: Data
    /// True for EC keys, which need ECDSA rather than RSA signatures.
    let isEllipticCurve: Bool
    private var usageBits: UInt16?
    private var ekus: [String] = []

    public var id: Data { der }
    public static func == (a: Certificate, b: Certificate) -> Bool { a.der == b.der }
    public func hash(into h: inout Hasher) { h.combine(der) }

    static let nameLabels = [
        "2.5.4.3": L("Common name"), "2.5.4.4": L("Surname"), "2.5.4.5": L("Serial number"), "2.5.4.6": L("Country"),
        "2.5.4.7": L("Locality"),
        "2.5.4.8": L("State or province"), "2.5.4.9": L("Address"), "2.5.4.10": L("Organization"),
        "2.5.4.11": L("Organizational unit"),
        "2.5.4.12": L("Job title"), "2.5.4.42": L("Name"), "2.5.4.46": L("DN qualifier"), "2.5.4.65": L("Pseudonym"),
        "2.5.4.97": L("Organization ID"), "1.2.840.113549.1.9.1": "Email", "0.9.2342.19200300.100.1.25": L("Domain"),
        "0.9.2342.19200300.100.1.1": L("User ID"),
    ]

    public init?(_ data: Data) {
        guard let root = ASN1(data), root.tag == 0x30, let tbs = root[0] else { return nil }
        der = root.full
        var c = tbs.children
        if c.first?.tag == 0xA0 { c.removeFirst() }
        guard c.count >= 6, let nb = c[3][0]?.time, let na = c[3][1]?.time else { return nil }
        serialDER = c[0].full
        serial = c[0].content.hexString
        issuerDER = c[2].full
        subjectDER = c[4].full
        spki = c[5].full
        func name(_ n: ASN1) -> [NamePart] {
            n.children.flatMap(\.children).compactMap { a in
                guard let o = a[0]?.oid, let v = a[1]?.string else { return nil }
                return NamePart(label: Self.nameLabels[o] ?? o, value: v, oid: o)
            }
        }
        issuer = name(c[2])
        subject = name(c[4])
        notBefore = nb
        notAfter = na
        let keyOID = c[5][0]?[0]?.oid
        isEllipticCurve = keyOID == "1.2.840.10045.2.1"
        if keyOID == "1.2.840.113549.1.1.1", let m = c[5][1].flatMap({ ASN1($0.bits) })?[0] {
            keyDescription = L("\(m.content.drop { $0 == 0 }.count * 8)-bit RSA")
        } else if keyOID == "1.2.840.10045.2.1" {
            let curves = ["1.2.840.10045.3.1.7": "P-256", "1.3.132.0.34": "P-384", "1.3.132.0.35": "P-521"]
            keyDescription = L("Elliptic curve ") + (curves[c[5][0]?[1]?.oid ?? ""] ?? "")
        } else {
            keyDescription = keyOID ?? L("unknown")
        }
        signatureAlgorithm =
            SignatureAlgorithm.parse(root[1], fallback: nil).map { s, h in
                (s == .ecdsa ? "ECDSA" : s == .pss ? "RSA-PSS" : "RSA") + " with " + h.rawValue
            } ?? root[1]?[0]?.oid ?? ""
        for e in c.first(where: { $0.tag == 0xA3 })?[0]?.children ?? [] {
            guard let o = e[0]?.oid, let v = e.children.last.flatMap({ ASN1($0.octets) }) else { continue }
            parseExtension(o, v)
        }
        emails += subject.filter { $0.oid == "1.2.840.113549.1.9.1" && !emails.contains($0.value) }.map(\.value)
    }

    private mutating func parseExtension(_ o: String, _ v: ASN1) {
        func uri(_ n: ASN1?) -> URL? { n?.tag == 0x86 ? n?.string.flatMap(URL.init(string:)) : nil }
        switch o {
        case "2.5.29.19": isCA = v[0]?.bool ?? false
        case "2.5.29.15":
            let b = v.bits
            let bits = UInt16(b.first ?? 0) << 8 | UInt16(b.count > 1 ? b[1] : 0)
            usageBits = bits
            let names = [
                L("Digital signature"), L("Non-repudiation"), L("Key encipherment"), L("Data encipherment"), L("Key agreement"),
                L("Certificate signing"), L("CRL signing"), L("Encipher only"), L("Decipher only"),
            ]
            keyUsage = names.enumerated().filter { bits & (0x8000 >> $0.offset) != 0 }.map(\.element)
        case "2.5.29.37":
            ekus = v.children.compactMap(\.oid)
            let n = [
                "1.3.6.1.5.5.7.3.1": "Server TLS", "1.3.6.1.5.5.7.3.2": "Client TLS", "1.3.6.1.5.5.7.3.3": L("Code signing"),
                "1.3.6.1.5.5.7.3.4": "Email",
                "1.3.6.1.5.5.7.3.8": L("Timestamp"), "1.3.6.1.5.5.7.3.36": L("Document signing"),
                "1.2.840.113583.1.1.5": L("Adobe documents"),
                "1.3.6.1.4.1.311.10.3.12": L("Microsoft document signing"), "1.3.6.1.5.5.7.3.9": L("OCSP signing"),
            ]
            extendedUsage = ekus.map { n[$0] ?? $0 }
        case "2.5.29.17": emails = v.children.filter { $0.tag == 0x81 }.compactMap(\.string)
        case "2.5.29.32": policies = v.children.compactMap { $0[0]?.oid }
        case "2.5.29.31":
            for point in v.children {
                for name in point[0]?.children.flatMap(\.children) ?? [] {
                    crlURLs += ([name] + name.children).compactMap(uri)
                }
            }
        case "1.3.6.1.5.5.7.1.1":
            for a in v.children {
                if a[0]?.oid == "1.3.6.1.5.5.7.48.1" { ocspURL = uri(a[1]) }
                if a[0]?.oid == "1.3.6.1.5.5.7.48.2" { issuerURL = uri(a[1]) }
            }
        case "1.3.6.1.5.5.7.1.3":
            for q in v.children {
                switch q[0]?.oid {
                case "0.4.0.1862.1.1": isQualified = true
                case "0.4.0.1862.1.4": usesSecureDevice = true
                case "0.4.0.1862.1.6": isSeal = q[1]?.children.contains { $0.oid == "0.4.0.1862.1.6.2" } ?? false
                default: break
                }
            }
        default: break
        }
    }

    private func part(_ n: [NamePart], _ o: String) -> String? { n.last { $0.oid == o }?.value }
    public var commonName: String {
        part(subject, "2.5.4.3") ?? [part(subject, "2.5.4.42"), part(subject, "2.5.4.4")].compactMap { $0 }.joined(separator: " ")
            .nonEmpty
            ?? part(subject, "2.5.4.10") ?? L("Untitled")
    }
    public var organization: String? { part(subject, "2.5.4.10") }
    public var issuerName: String { part(issuer, "2.5.4.3") ?? part(issuer, "2.5.4.10") ?? L("Unknown") }
    public var issuerCountry: String? { part(issuer, "2.5.4.6")?.uppercased() }
    /// Italian tax code in ETSI format (`TINIT-…` / `IT:…`).
    public var fiscalCode: String? {
        guard let s = part(subject, "2.5.4.5") else { return nil }
        for p in ["TINIT-", "IT:"] where s.hasPrefix(p) { return String(s.dropFirst(p.count)) }
        return nil
    }
    public var isSelfSigned: Bool { subjectDER == issuerDER }
    public func isValid(at d: Date) -> Bool { d >= notBefore && d <= notAfter }
    public var sha256: Data { Hash.sha256(der) }
    public var sha1: Data { Hash.sha1(der) }
    public var canSignDocuments: Bool {
        guard !isCA || isSelfSigned else { return false }
        if let u = usageBits, u & 0xC000 == 0 { return false }
        // Rule out certificates meant only for TLS or code signing
        let general: Set = [
            "1.3.6.1.5.5.7.3.4", "1.3.6.1.5.5.7.3.36", "1.2.840.113583.1.1.5", "1.3.6.1.4.1.311.10.3.12", "2.5.29.37.0",
        ]
        return ekus.isEmpty || !general.isDisjoint(with: ekus) || isQualified || ekus == ["1.3.6.1.5.5.7.3.2"]
    }
    var canSignOCSP: Bool { ekus.contains("1.3.6.1.5.5.7.3.9") }
    public var secCertificate: SecCertificate? { SecCertificateCreateWithData(nil, der as CFData) }
    public var publicKey: SecKey? { secCertificate.flatMap(SecCertificateCopyKey) }
    public var pem: String {
        "-----BEGIN CERTIFICATE-----\n" + der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
            + "\n-----END CERTIFICATE-----\n"
    }
    /// Hash of the public key (BIT STRING content), used by OCSP.
    var keyHash: Data { Hash.sha1(ASN1(spki)?[1]?.bits ?? Data()) }

    func isSigned(by issuer: Certificate) -> Bool {
        guard issuer.subjectDER == issuerDER, let key = issuer.publicKey, let root = ASN1(der), let tbs = root[0],
            let alg = SignatureAlgorithm.parse(root[1], fallback: nil), let sig = root[2]?.bits
        else { return false }
        return SignatureAlgorithm.verify(key, alg, digest: alg.1.digest(tbs.full), signature: sig)
    }

    // MARK: Creation

    public struct Request: Sendable {
        public var name = "", organization = "", email = "", country = ""
        public var years = 5
        public var useEllipticCurve = false
        public init() {}
    }

    /// Self-signed certificate suitable for signing documents.
    static func selfSigned(_ r: Request, key: SecKey) throws -> Certificate {
        guard let pub = SecKeyCopyPublicKey(key), let ext = SecKeyCopyExternalRepresentation(pub, nil) as Data? else {
            throw PDFError.signing(L("The public key could not be read."))
        }
        let ec = r.useEllipticCurve
        let alg =
            ec
            ? ASN1.seq(ASN1.oid("1.2.840.10045.2.1"), ASN1.oid("1.2.840.10045.3.1.7"))
            : ASN1.seq(ASN1.oid("1.2.840.113549.1.1.1"), ASN1.null)
        let sigAlg = ec ? ASN1.seq(ASN1.oid("1.2.840.10045.4.3.2")) : ASN1.seq(ASN1.oid("1.2.840.113549.1.1.11"), ASN1.null)
        func rdn(_ o: String, _ v: Data) -> Data { ASN1.set([ASN1.seq(ASN1.oid(o), v)]) }
        var dn: [Data] = []
        if r.country.count == 2 { dn.append(rdn("2.5.4.6", ASN1.tlv(0x13, Data(r.country.uppercased().utf8)))) }
        if !r.organization.isEmpty { dn.append(rdn("2.5.4.10", ASN1.utf8(r.organization))) }
        dn.append(rdn("2.5.4.3", ASN1.utf8(r.name)))
        let name = ASN1.seq(dn)
        func x(_ o: String, critical: Bool = false, _ v: Data) -> Data {
            critical ? ASN1.seq(ASN1.oid(o), ASN1.yes, ASN1.octet(v)) : ASN1.seq(ASN1.oid(o), ASN1.octet(v))
        }
        let ski = ASN1.octet(Hash.sha1(ext))
        var exts = [
            x("2.5.29.19", critical: true, ASN1.seq()), x("2.5.29.15", critical: true, ASN1.bitString(Data([0xC0]), unused: 6)),
            x("2.5.29.37", ASN1.seq(["1.3.6.1.5.5.7.3.4", "1.3.6.1.5.5.7.3.36", "1.2.840.113583.1.1.5"].map(ASN1.oid))),
            x("2.5.29.14", ski),
        ]
        if !r.email.isEmpty { exts.append(x("2.5.29.17", ASN1.seq(ASN1.ctx(1, Data(r.email.utf8), constructed: false)))) }
        let start = Date().addingTimeInterval(-60)
        let end = Calendar(identifier: .gregorian).date(byAdding: .year, value: max(1, r.years), to: start)!
        var serial = Cipher.random(16)
        serial[0] = serial[0] & 0x7F | 0x40
        let tbs = ASN1.seq(
            ASN1.ctx(0, ASN1.int(2)), ASN1.uint(serial), sigAlg, name, ASN1.seq(ASN1.time(start), ASN1.time(end)), name,
            ASN1.seq(alg, ASN1.bitString(ext)), ASN1.ctx(3, ASN1.seq(exts)))
        var err: Unmanaged<CFError>?
        guard
            let sig = SecKeyCreateSignature(
                key, ec ? .ecdsaSignatureMessageX962SHA256 : .rsaSignatureMessagePKCS1v15SHA256, tbs as CFData, &err) as Data?
        else {
            throw PDFError.signing(L("The certificate could not be created: \(err!.takeRetainedValue().localizedDescription)"))
        }
        guard let c = Certificate(ASN1.seq(tbs, sigAlg, ASN1.bitString(sig))), c.secCertificate != nil else {
            throw PDFError.signing(L("The generated certificate is not valid."))
        }
        return c
    }
}

extension String { var nonEmpty: String? { isEmpty ? nil : self } }

// MARK: - Signing credentials

public struct SigningCredential: Identifiable, @unchecked Sendable {
    public enum Source: Sendable { case keychain, token, file }
    public let key: SecKey
    public let certificate: Certificate
    /// Intermediate certificates, without the root.
    public let chain: [Certificate]
    public let source: Source
    public var id: Data { certificate.der }

    init(key: SecKey, certificate: Certificate, chain: [Certificate], source: Source) {
        self.key = key
        self.certificate = certificate
        self.chain = chain
        self.source = source
    }

    init?(identity: SecIdentity, extra: [Certificate] = [], source: Source? = nil) {
        var k: SecKey?
        var c: SecCertificate?
        guard SecIdentityCopyPrivateKey(identity, &k) == errSecSuccess, SecIdentityCopyCertificate(identity, &c) == errSecSuccess,
            let k, let c, let cert = Certificate(SecCertificateCopyData(c) as Data)
        else { return nil }
        let attrs = SecKeyCopyAttributes(k) as? [CFString: Any]
        let token = attrs?[kSecAttrTokenID] != nil
        let full = Trust.evaluate(cert, intermediates: extra, at: Date(), network: false).chain
        self.init(
            key: k, certificate: cert, chain: full.dropFirst().filter { !$0.isSelfSigned },
            source: source ?? (token ? .token : .keychain))
    }

    /// Keychain identities, including smart cards and tokens with a CryptoTokenKit driver.
    public static func available() -> [SigningCredential] {
        var out: [SigningCredential] = []
        for q in [[:], [kSecAttrAccessGroup: kSecAttrAccessGroupToken]] as [[CFString: Any]] {
            var query = q
            query[kSecClass] = kSecClassIdentity
            query[kSecMatchLimit] = kSecMatchLimitAll
            query[kSecReturnRef] = true
            var r: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &r) == errSecSuccess, let list = r as? [SecIdentity] else {
                continue
            }
            for i in list { if let c = SigningCredential(identity: i), !out.contains(where: { $0.id == c.id }) { out.append(c) } }
        }
        return out.sorted {
            let a = $0.certificate
            let b = $1.certificate
            let now = Date()
            let ra = (a.isValid(at: now) ? 0 : 4) + (a.canSignDocuments ? 0 : 2) + (a.isQualified ? 0 : 1)
            let rb = (b.isValid(at: now) ? 0 : 4) + (b.canSignDocuments ? 0 : 2) + (b.isQualified ? 0 : 1)
            return ra == rb ? a.commonName < b.commonName : ra < rb
        }
    }

    /// Opens a .p12/.pfx file without touching the keychain.
    public static func load(p12: Data, password: String) throws -> [SigningCredential] {
        var items: CFArray?
        let st = SecPKCS12Import(
            p12 as CFData, [kSecImportExportPassphrase: password, kSecImportToMemoryOnly: true] as CFDictionary, &items)
        if st == errSecAuthFailed || st == errSecPkcs12VerifyFailure { throw PDFError.signing(L("Wrong certificate password.")) }
        guard st == errSecSuccess, let list = items as? [[CFString: Any]] else {
            throw PDFError.signing(L("Unreadable file: \(SecCopyErrorMessageString(st, nil) as String? ?? L("error \(st)"))"))
        }
        let out = list.compactMap { d -> SigningCredential? in
            guard let i = d[kSecImportItemIdentity] else { return nil }
            let extra = (d[kSecImportItemCertChain] as? [SecCertificate] ?? []).compactMap {
                Certificate(SecCertificateCopyData($0) as Data)
            }
            return SigningCredential(identity: i as! SecIdentity, extra: extra, source: .file)
        }
        guard !out.isEmpty else { throw PDFError.signing(L("The file does not contain a private key with a certificate.")) }
        return out
    }

    /// Generates a key and a self-signed certificate. `store` keeps them in the login keychain.
    public static func create(_ r: Certificate.Request, store: Bool) throws -> SigningCredential {
        var a: [CFString: Any] = [
            kSecAttrKeyType: r.useEllipticCurve ? kSecAttrKeyTypeECSECPrimeRandom : kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: r.useEllipticCurve ? 256 : 3072,
        ]
        if store { a[kSecPrivateKeyAttrs] = [kSecAttrIsPermanent: true, kSecAttrLabel: r.name] as [CFString: Any] }
        var err: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(a as CFDictionary, &err) else {
            throw PDFError.signing(L("The key could not be created: \(err!.takeRetainedValue().localizedDescription)"))
        }
        let cert = try Certificate.selfSigned(r, key: key)
        if store {
            let st = SecItemAdd(
                [kSecClass: kSecClassCertificate, kSecValueRef: cert.secCertificate!, kSecAttrLabel: r.name] as CFDictionary, nil)
            guard st == errSecSuccess || st == errSecDuplicateItem else {
                throw PDFError.signing(
                    L(
                        "The certificate could not be saved to the keychain: \(SecCopyErrorMessageString(st, nil) as String? ?? "\(st)")"
                    ))
            }
        }
        return SigningCredential(key: key, certificate: cert, chain: [], source: store ? .keychain : .file)
    }
}

// MARK: - Trust

public enum TrustStatus: Equatable, Sendable {
    case trusted
    case euTrusted(String)
    case selfSigned
    case expired
    case untrusted(String)

    public var isTrusted: Bool {
        switch self {
        case .trusted, .euTrusted: true
        default: false
        }
    }
}

enum Trust {
    static func evaluate(_ c: Certificate, intermediates: [Certificate], at date: Date, network: Bool) -> (
        status: TrustStatus, chain: [Certificate]
    ) {
        let local = localChain(c, intermediates)
        let certs = ([c] + intermediates).compactMap(\.secCertificate)
        var t: SecTrust?
        guard !certs.isEmpty, SecTrustCreateWithCertificates(certs as CFArray, SecPolicyCreateBasicX509(), &t) == errSecSuccess,
            let t
        else {
            return (.untrusted(L("Unreadable certificate")), local)
        }
        SecTrustSetVerifyDate(t, date as CFDate)
        SecTrustSetNetworkFetchAllowed(t, network)
        var err: CFError?
        let ok = SecTrustEvaluateWithError(t, &err)
        var chain = (SecTrustCopyCertificateChain(t) as? [SecCertificate] ?? []).compactMap {
            Certificate(SecCertificateCopyData($0) as Data)
        }
        if chain.count < local.count { chain = local }
        if ok { return (.trusted, chain) }
        if !c.isValid(at: date) { return (.expired, chain) }
        if c.isSelfSigned { return (.selfSigned, chain) }
        return (.untrusted(L("macOS does not recognize the authority “\((chain.last ?? c).issuerName)”")), chain)
    }

    static func localChain(_ c: Certificate, _ pool: [Certificate]) -> [Certificate] {
        var out = [c]
        while let l = out.last, !l.isSelfSigned, let n = pool.first(where: { l.isSigned(by: $0) }), !out.contains(n) {
            out.append(n)
        }
        return out
    }
}
