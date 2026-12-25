import Foundation

/// CAdES envelope (`.pdf.p7m`), widely used by Italian public administration.
public struct P7M: Sendable {
    public struct Signer: Identifiable, Sendable {
        public var id = UUID()
        public var certificate: Certificate?
        public var chain: [Certificate]
        public var integrity: Integrity
        public var trust: TrustStatus
        public var date: Date?
        public var timestamp: TimestampInfo?
        public var algorithm: String
    }
    public var content: Data
    public var signers: [Signer]

    public init(_ raw: Data) throws {
        var d = raw
        // Some tools store the envelope as Base64 or PEM
        if d.first != 0x30, let s = String(data: d, encoding: .ascii),
            let b = Data(base64Encoded: s.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-") }.joined())
        {
            d = b
        }
        var all: [Signer] = []
        // Signatures can be nested
        while let m = CMSMessage(d), let c = m.content {
            for s in m.signers {
                let ok =
                    s.digestAlgorithm.map { s.verify(contentDigest: $0.digest(c), contentType: m.contentType) }
                    ?? .unsupported(L("Unknown hash"))
                let ts = s.unsigned(OID.timestampToken).flatMap { t in CMSMessage.timestamp(t.full) { $0.digest(s.signature) } }
                let when = ts?.date ?? s.signingTime
                let t = s.certificate.map {
                    Trust.evaluate($0, intermediates: m.certificates, at: when ?? Date(), network: false)
                }
                all.append(
                    Signer(
                        certificate: s.certificate, chain: t?.chain ?? [], integrity: ok,
                        trust: t?.status ?? .untrusted(L("Certificate missing")),
                        date: when, timestamp: ts, algorithm: s.digestAlgorithm?.rawValue ?? "?"))
            }
            d = c
        }
        guard !all.isEmpty else { throw PDFError.signing(L("The file is not a valid signed envelope.")) }
        content = d
        signers = all
    }

    public static func sign(_ data: Data, options o: SigningOptions) async throws -> Data {
        try await CMSMessage.sign(
            digest: o.hash.digest(data), hash: o.hash, credential: o.credential, attached: data, signingTime: o.date.date,
            timestamp: o.timestamp.map { t in { try await TimestampClient.token(for: $0, server: t) } })
    }
}
