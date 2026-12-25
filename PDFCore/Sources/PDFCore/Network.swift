import Foundation
import Security

enum HTTP {
    static func fetch(
        _ url: URL, body: Data? = nil, type: String? = nil, user: String = "", password: String = "", timeout: Double = 20
    ) async throws -> Data {
        var r = URLRequest(url: url, timeoutInterval: timeout)
        if let body {
            r.httpMethod = "POST"
            r.httpBody = body
        }
        if let type { r.setValue(type, forHTTPHeaderField: "Content-Type") }
        r.setValue("PDFInspector", forHTTPHeaderField: "User-Agent")
        if !user.isEmpty {
            r.setValue("Basic " + Data("\(user):\(password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        }
        let (d, resp) = try await URLSession(configuration: .ephemeral).data(for: r)
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
            throw PDFError.io(L("\(url.host() ?? L("The server")) responded with error \(h.statusCode)."))
        }
        return d
    }
}

enum TimestampClient {
    static func token(for signature: Data, server: TimestampServer) async throws -> Data {
        try await token(digest: Hash.sha256(signature), server: server)
    }
    static func token(digest: Data, server: TimestampServer) async throws -> Data {
        let req = ASN1.seq(
            ASN1.int(1), ASN1.seq(HashAlgorithm.sha256.identifier, ASN1.octet(digest)), ASN1.uint(Cipher.random(8)), ASN1.yes)
        let d = try await HTTP.fetch(
            server.url, body: req, type: "application/timestamp-query", user: server.user, password: server.password)
        guard let r = ASN1(d), let st = r[0]?[0]?.int else {
            throw PDFError.signing(L("Invalid response from the timestamp server."))
        }
        guard st <= 1, let t = r[1] else { throw PDFError.signing(L("The server refused the timestamp request (status \(st)).")) }
        guard let i = CMSMessage.timestamp(t.full, over: { _ in digest }), i.integrity == .valid else {
            throw PDFError.signing(L("The timestamp received is not valid."))
        }
        return t.full
    }
}

// MARK: - Revocation and long-term validation

public enum RevocationStatus: Sendable, Equatable {
    case good(source: String)
    case revoked(Date?)
    case unknown(String)
}

public enum Revocation {
    struct Evidence {
        var status: RevocationStatus
        var ocsp: Data?
        var crl: Data?
    }

    public static func check(_ c: Certificate, issuer: Certificate) async -> RevocationStatus { await evidence(c, issuer).status }

    static func evidence(_ c: Certificate, _ issuer: Certificate) async -> Evidence {
        var failure = L("The certificate does not say where to check for revocation")
        if let url = c.ocspURL {
            do { return try await ocsp(c, issuer, url) } catch { failure = error.localizedDescription }
        }
        for url in c.crlURLs where url.scheme?.hasPrefix("http") == true {
            do { return try await crl(c, issuer, url) } catch { failure = error.localizedDescription }
        }
        return Evidence(status: .unknown(failure))
    }

    private static func ocsp(_ c: Certificate, _ issuer: Certificate, _ url: URL) async throws -> Evidence {
        let id = ASN1.seq(
            HashAlgorithm.sha1.identifier, ASN1.octet(Hash.sha1(issuer.subjectDER)), ASN1.octet(issuer.keyHash), c.serialDER)
        let d = try await HTTP.fetch(url, body: ASN1.seq(ASN1.seq(ASN1.seq(ASN1.seq(id)))), type: "application/ocsp-request")
        guard let r = ASN1(d), r[0]?.int == 0, let basic = r[1]?[0]?[1].flatMap({ ASN1($0.octets) }), let tbs = basic[0] else {
            throw PDFError.io(L("The OCSP server gave no usable response"))
        }
        // Signed by the issuer or by a responder it delegated
        var responders = [issuer]
        if let embedded = basic.children.first(where: { $0.tag == 0xA0 }), let list = embedded[0] {
            let certificates: [Certificate] = list.children.compactMap { Certificate($0.full) }
            responders += certificates.filter { $0.isSigned(by: issuer) && $0.canSignOCSP }
        }
        guard let alg = SignatureAlgorithm.parse(basic[1], fallback: nil), let sig = basic[2]?.bits,
            responders.contains(where: {
                $0.publicKey.map { SignatureAlgorithm.verify($0, alg, digest: alg.1.digest(tbs.full), signature: sig) } ?? false
            })
        else { throw PDFError.io(L("The OCSP response is not properly signed")) }
        for s in tbs.children.last(where: { $0.tag == 0x30 && $0[0]?.tag == 0x30 })?.children ?? []
        where s[0]?[3]?.full == c.serialDER {
            switch (s[1]?.tag ?? 0) & 0x1F {
            case 0: return Evidence(status: .good(source: "OCSP"), ocsp: r.full)
            case 1: return Evidence(status: .revoked(s[1]?[0]?.time), ocsp: r.full)
            default: return Evidence(status: .unknown(L("The OCSP server does not know this certificate")))
            }
        }
        throw PDFError.io(L("The OCSP response is about a different certificate"))
    }

    private static func crl(_ c: Certificate, _ issuer: Certificate, _ url: URL) async throws -> Evidence {
        var d = try await HTTP.fetch(url)
        if d.starts(with: Data("-----".utf8)), let s = String(data: d, encoding: .ascii),
            let b = Data(
                base64Encoded: s.split(separator: "\n").filter { !$0.hasPrefix("-") }.joined(), options: .ignoreUnknownCharacters)
        {
            d = b
        }
        guard let r = ASN1(d), let tbs = r[0], let alg = SignatureAlgorithm.parse(r[1], fallback: nil), let sig = r[2]?.bits,
            let key = issuer.publicKey, SignatureAlgorithm.verify(key, alg, digest: alg.1.digest(tbs.full), signature: sig)
        else {
            throw PDFError.io(L("The revocation list is unreadable or not signed by the issuer"))
        }
        // revokedCertificates is the only SEQUENCE after the dates
        let kids = tbs.children
        let lastDate = kids.lastIndex { $0.tag == 0x17 || $0.tag == 0x18 } ?? 0
        if lastDate + 1 < kids.count, kids[lastDate + 1].tag == 0x30 {
            for e in kids[lastDate + 1].children where e[0]?.full == c.serialDER {
                return Evidence(status: .revoked(e[1]?.time), crl: r.full)
            }
        }
        return Evidence(status: .good(source: "CRL"), crl: r.full)
    }

    /// Embeds certificates and validity evidence (DSS) so the signature stays verifiable over time.
    public static func addLTV(_ data: Data, password: String = "") async throws -> (data: Data, warnings: [String]) {
        let f = try PDFFile(data: data, password: password)
        let sigs = Signatures.verify(f, network: true)
        guard !sigs.isEmpty else { throw PDFError.signing(L("The document contains no signatures.")) }
        var certs: [Data] = []
        var ocsps: [Data] = []
        var crls: [Data] = []
        var warnings: [String] = []
        var done = Set<Data>()
        for chain in sigs.flatMap({ [$0.chain, $0.timestamp?.chain ?? []] }) {
            for (i, c) in chain.enumerated() where done.insert(c.der).inserted {
                certs.append(c.der)
                guard !c.isSelfSigned else { continue }
                guard i + 1 < chain.count else {
                    warnings.append(L("\(c.commonName): issuer not available"))
                    continue
                }
                let e = await evidence(c, chain[i + 1])
                if let o = e.ocsp { ocsps.append(o) }
                if let l = e.crl { crls.append(l) }
                if case .unknown(let why) = e.status { warnings.append("\(c.commonName): \(why)") }
                if case .revoked = e.status { warnings.append(L("\(c.commonName): certificate revoked")) }
            }
        }
        guard !ocsps.isEmpty || !crls.isEmpty else {
            throw PDFError.signing(L("No validity evidence is available.") + (warnings.first.map { " \($0)." } ?? ""))
        }
        let ed = PDFEditor(f)
        var cat = ed.catalog
        ed.updateDict(in: &cat, key: "DSS") { d in
            d["Type"] = .name("DSS")
            for (k, list) in [("Certs", certs), ("OCSPs", ocsps), ("CRLs", crls)] where !list.isEmpty {
                let old = ed.resolve(d[k])?.arrayValue ?? []
                let known = Set(old.compactMap { ed.resolve($0)?.streamValue.flatMap(f.decoded) })
                d[k] = .array(
                    old
                        + list.filter { !known.contains($0) }.map {
                            .ref(ed.add(.stream(PDFStream(dict: ["Filter": .name("FlateDecode")], raw: Zlib.deflate($0)))))
                        })
            }
        }
        ed.catalog = cat
        return (ed.incremental().data, warnings)
    }
}

// MARK: - eIDAS trusted lists

/// Checks authorities against the official lists of EU qualified providers.
public actor EUTrustList {
    public static let shared = EUTrustList()
    private var cache: [String: [(cert: Certificate, provider: String)]] = [:]
    private var pointers: [String: URL] = [:]

    public func provider(for chain: [Certificate]) async throws -> String? {
        guard let country = chain.lazy.compactMap(\.issuerCountry).first else { return nil }
        let list = try await services(country)
        for c in chain {
            for s in list where s.cert == c || s.cert.spki == c.spki || c.isSigned(by: s.cert) { return s.provider }
        }
        return nil
    }

    func services(_ country: String) async throws -> [(cert: Certificate, provider: String)] {
        if let c = cache[country] { return c }
        if pointers.isEmpty {
            let doc = try XMLDocument(
                data: try await HTTP.fetch(URL(string: "https://ec.europa.eu/tools/lotl/eu-lotl.xml")!, timeout: 40),
                options: .nodeLoadExternalEntitiesNever)
            for p in try doc.nodes(forXPath: "//*[local-name()='OtherTSLPointer']") {
                guard let u = try p.nodes(forXPath: "*[local-name()='TSLLocation']").first?.stringValue,
                    u.lowercased().hasSuffix(".xml") || u.contains("xml"),
                    let t = try p.nodes(forXPath: ".//*[local-name()='SchemeTerritory']").first?.stringValue,
                    let url = URL(string: u)
                else { continue }
                pointers[t.uppercased()] = url
            }
        }
        guard let url = pointers[country == "GR" ? "EL" : country] else { return [] }
        let doc = try XMLDocument(data: try await HTTP.fetch(url, timeout: 40), options: .nodeLoadExternalEntitiesNever)
        var out: [(Certificate, String)] = []
        for tsp in try doc.nodes(forXPath: "//*[local-name()='TrustServiceProvider']") {
            let name =
                try tsp.nodes(forXPath: "*[local-name()='TSPInformation']/*[local-name()='TSPName']/*[local-name()='Name']")
                .first?.stringValue ?? L("Qualified provider")
            for s in try tsp.nodes(forXPath: ".//*[local-name()='ServiceInformation']") {
                let type = try s.nodes(forXPath: "*[local-name()='ServiceTypeIdentifier']").first?.stringValue ?? ""
                let status = try s.nodes(forXPath: "*[local-name()='ServiceStatus']").first?.stringValue ?? ""
                guard type.hasSuffix("CA/QC") || type.hasSuffix("TSA/QTST"), status.hasSuffix("granted") else { continue }
                for x in try s.nodes(forXPath: ".//*[local-name()='X509Certificate']") {
                    if let d = Data(base64Encoded: x.stringValue ?? "", options: .ignoreUnknownCharacters), let c = Certificate(d)
                    {
                        out.append((c, name))
                    }
                }
            }
        }
        cache[country] = out
        return out
    }
}
