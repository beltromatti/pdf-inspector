import Foundation
import Security

enum OID {
    static let data = "1.2.840.113549.1.7.1", signedData = "1.2.840.113549.1.7.2", tstInfo = "1.2.840.113549.1.9.16.1.4"
    static let contentType = "1.2.840.113549.1.9.3", messageDigest = "1.2.840.113549.1.9.4", signingTime = "1.2.840.113549.1.9.5"
    static let signingCertV1 = "1.2.840.113549.1.9.16.2.12", signingCertV2 = "1.2.840.113549.1.9.16.2.47"
    static let timestampToken = "1.2.840.113549.1.9.16.2.14"
}

public enum Integrity: Equatable, Sendable {
    case valid
    case modified
    case invalidSignature
    case unsupported(String)
}

public struct TimestampInfo: Sendable {
    public var date: Date
    public var authority: Certificate?
    public var integrity: Integrity
    public var trust: TrustStatus
    public var hash: HashAlgorithm?
    public var chain: [Certificate]
    public var token: Data
}

/// CMS/PKCS#7 SignedData envelope.
struct CMSMessage {
    struct Signer {
        var digestAlgorithm: HashAlgorithm?
        var algorithm: (HashAlgorithm.Scheme, HashAlgorithm)?
        var signedAttrs: ASN1?
        var signature: Data
        var unsignedAttrs: ASN1?
        var certificate: Certificate?

        func attribute(_ o: String) -> ASN1? { signedAttrs?.children.first { $0[0]?.oid == o }?[1]?[0] }
        func unsigned(_ o: String) -> ASN1? { unsignedAttrs?.children.first { $0[0]?.oid == o }?[1]?[0] }
        var signingTime: Date? { attribute(OID.signingTime)?.time }

        /// The ESS attribute ties the signature to that exact certificate.
        var bindsCertificate: Bool? {
            guard let certificate else { return nil }
            if let a = attribute(OID.signingCertV2)?[0]?[0] {
                let first = a[0]
                let custom = first?.tag == 0x30
                guard let h = custom ? HashAlgorithm(oid: first?[0]?.oid) : .sha256, let v = custom ? a[1]?.octets : first?.octets
                else { return false }
                return h.digest(certificate.der) == v
            }
            if let v = attribute(OID.signingCertV1)?[0]?[0]?[0]?.octets { return Hash.sha1(certificate.der) == v }
            return nil
        }

        func verify(contentDigest: Data, contentType: String) -> Integrity {
            guard let certificate, let key = certificate.publicKey else { return .unsupported(L("Signer certificate missing")) }
            guard let algorithm else { return .unsupported(L("Unknown signature algorithm")) }
            guard let signedAttrs else {
                return SignatureAlgorithm.verify(key, algorithm, digest: contentDigest, signature: signature) ? .valid : .modified
            }
            guard attribute(OID.messageDigest)?.octets == contentDigest else { return .modified }
            if let t = attribute(OID.contentType)?.oid, t != contentType { return .invalidSignature }
            var tbs = signedAttrs.full
            tbs[tbs.startIndex] = 0x31
            guard SignatureAlgorithm.verify(key, algorithm, digest: algorithm.1.digest(tbs), signature: signature) else {
                return .invalidSignature
            }
            return bindsCertificate == false ? .invalidSignature : .valid
        }
    }

    var der: Data
    var contentType: String
    var content: Data?
    var certificates: [Certificate] = []
    var signers: [Signer] = []

    init?(_ data: Data) {
        guard let root = ASN1(data), root[0]?.oid == OID.signedData, let sd = root[1]?[0] else { return nil }
        der = root.full
        let c = sd.children
        guard c.count >= 4 else { return nil }
        contentType = c[2][0]?.oid ?? OID.data
        content = c[2][1]?[0]?.octets
        for n in c[3...] where n.tag == 0xA0 { certificates = n.children.compactMap { Certificate($0.full) } }
        guard let infos = c.last(where: { $0.tag == 0x31 }) else { return nil }
        for s in infos.children {
            let p = s.children
            guard p.count >= 5 else { continue }
            var i = 2
            let h = HashAlgorithm(oid: p[i][0]?.oid)
            i += 1
            var sa: ASN1?
            if p[i].tag == 0xA0 {
                sa = p[i]
                i += 1
            }
            guard i + 1 < p.count else { continue }
            let alg = SignatureAlgorithm.parse(p[i], fallback: h)
            let sig = p[i + 1].octets
            let ua = i + 2 < p.count && p[i + 2].tag == 0xA1 ? p[i + 2] : nil
            let cert: Certificate? =
                p[1].tag == 0x30
                ? certificates.first { $0.issuerDER == p[1][0]?.full && $0.serialDER == p[1][1]?.full }
                : certificates.first { $0.keyHash == p[1].content }
            signers.append(
                Signer(
                    digestAlgorithm: h, algorithm: alg, signedAttrs: sa, signature: sig, unsignedAttrs: ua,
                    certificate: cert ?? (certificates.count == 1 ? certificates[0] : nil)))
        }
        guard !signers.isEmpty else { return nil }
    }

    // MARK: Timestamp

    static func timestamp(_ token: Data, over stamped: (HashAlgorithm) -> Data) -> TimestampInfo? {
        guard let m = CMSMessage(token), m.contentType == OID.tstInfo, let c = m.content, let tst = ASN1(c),
            let s = m.signers.first,
            let date = tst.children.first(where: { $0.tag == 0x18 })?.time
        else { return nil }
        let h = HashAlgorithm(oid: tst[2]?[0]?[0]?.oid)
        var ok: Integrity = .unsupported(L("Unknown hash"))
        if let h, let sh = s.digestAlgorithm {
            ok = tst[2]?[1]?.octets == stamped(h) ? s.verify(contentDigest: sh.digest(c), contentType: OID.tstInfo) : .modified
        }
        var trust = TrustStatus.untrusted(L("Timestamp certificate missing"))
        var chain: [Certificate] = []
        if let cert = s.certificate {
            (trust, chain) = Trust.evaluate(cert, intermediates: m.certificates, at: date, network: false)
        }
        return TimestampInfo(
            date: date, authority: s.certificate, integrity: ok, trust: trust, hash: h, chain: chain, token: token)
    }

    // MARK: Creation

    /// CAdES signature with contentType, messageDigest and signing-certificate-v2 as signed attributes.
    static func sign(
        digest: Data, hash: HashAlgorithm, credential c: SigningCredential, attached: Data? = nil, signingTime: Date? = nil,
        timestamp: ((Data) async throws -> Data)? = nil
    ) async throws -> Data {
        func attr(_ o: String, _ v: Data) -> Data { ASN1.seq(ASN1.oid(o), ASN1.set([v])) }
        let certHash = ASN1.octet(hash.digest(c.certificate.der))
        let ess = hash == .sha256 ? ASN1.seq(certHash) : ASN1.seq(ASN1.seq(ASN1.oid(hash.oid)), certHash)
        var attrs = [
            attr(OID.contentType, ASN1.oid(OID.data)), attr(OID.messageDigest, ASN1.octet(digest)),
            attr(OID.signingCertV2, ASN1.seq(ASN1.seq(ess))),
        ]
        if let signingTime { attrs.append(attr(OID.signingTime, ASN1.time(signingTime))) }
        let set = ASN1.set(attrs)

        let ec = c.certificate.isEllipticCurve
        guard let alg = hash.secAlgorithm(ec ? .ecdsa : .pkcs1), SecKeyIsAlgorithmSupported(c.key, .sign, alg) else {
            throw PDFError.signing(L("The key does not support signing with \(hash.rawValue)."))
        }
        var err: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(c.key, alg, hash.digest(set) as CFData, &err) as Data? else {
            throw PDFError.signing(L("Signing failed: \(err!.takeRetainedValue().localizedDescription)"))
        }
        let sigAlg =
            ec
            ? ASN1.seq(
                ASN1.oid(
                    ["SHA-256": "1.2.840.10045.4.3.2", "SHA-384": "1.2.840.10045.4.3.3"][hash.rawValue] ?? "1.2.840.10045.4.3.4"))
            : ASN1.seq(ASN1.oid("1.2.840.113549.1.1.1"), ASN1.null)
        var unsigned = Data()
        if let timestamp { unsigned = ASN1.ctx(1, attr(OID.timestampToken, try await timestamp(sig))) }
        var implicit = set
        implicit[0] = 0xA0
        let info = ASN1.seq(
            ASN1.int(1), ASN1.seq(c.certificate.issuerDER, c.certificate.serialDER), hash.identifier, implicit, sigAlg,
            ASN1.octet(sig), unsigned)
        let encap = attached.map { ASN1.seq(ASN1.oid(OID.data), ASN1.ctx(0, ASN1.octet($0))) } ?? ASN1.seq(ASN1.oid(OID.data))
        let certs = ([c.certificate] + c.chain).map(\.der).sorted { $0.lexicographicallyPrecedes($1) }.reduce(Data(), +)
        return ASN1.seq(
            ASN1.oid(OID.signedData),
            ASN1.ctx(0, ASN1.seq(ASN1.int(1), ASN1.set([hash.identifier]), encap, ASN1.ctx(0, certs), ASN1.set([info]))))
    }
}
