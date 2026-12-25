import CoreGraphics
import Foundation

public enum Certification: Int, Sendable, CaseIterable, Identifiable {
    case noChanges = 1
    case forms = 2
    case formsAndComments = 3
    public var id: Int { rawValue }
    public var label: String {
        switch self {
        case .noChanges: L("No changes allowed")
        case .forms: L("Form filling and signatures only")
        case .formsAndComments: L("Forms, signatures and comments")
        }
    }
}

public struct SignatureInfo: Identifiable, Sendable {
    public enum Coverage: Equatable, Sendable {
        case wholeFile
        /// The signature covers up to the given revision and the document grew afterwards.
        case revision(Int)
        case broken
    }
    public var id: Int
    public var fieldName: String
    public var page: Int?
    public var rect: CGRect
    public var isTimestamp = false
    public var name: String?
    public var reason: String?
    public var location: String?
    public var contact: String?
    public var claimedDate: PDFDate?
    public var subFilter: String
    public var application: String?
    public var byteRange: [Int]
    public var coverage: Coverage
    public var integrity: Integrity
    public var trust: TrustStatus
    public var certification: Certification?
    public var signer: Certificate?
    public var chain: [Certificate] = []
    public var embeddedCertificates: [Certificate] = []
    public var algorithm: String?
    public var hash: HashAlgorithm?
    public var timestamp: TimestampInfo?
    public var signingTime: Date?
    public var isPAdES: Bool { subFilter.hasPrefix("ETSI") }
    public var hasLTV = false
    public var changesAfter: [RevisionChange] = []
    public var contents: Data

    /// Offset where the signed part of the file ends.
    var signedEnd: Int { byteRange.dropFirst(2).reduce(0, +) }
    /// Most reliable moment available: the timestamp first, then the claimed date.
    public var bestDate: Date? { timestamp?.date ?? signingTime ?? claimedDate?.date }
    public var signerName: String { signer?.commonName ?? name ?? L("Unknown signer") }
    /// Intact, with no content changes after signing.
    public var isSound: Bool { integrity == .valid && coverage != .broken && !changesAfter.contains(where: \.affectsContent) }
}

public struct RevisionChange: Identifiable, Hashable, Sendable {
    public enum Kind: Sendable { case metadata, signature, annotation, form, validation, structure, content }
    public var kind: Kind
    public var label: String
    public var objects: [Int]
    public var id: String { label }
    public var affectsContent: Bool { kind == .content }
}

public struct SignatureField: Sendable {
    public var ref: ObjRef
    public var name: String
    public var type: String
    public var value: PDFObject?
    public var widgets: [ObjRef]
}

extension PDFFile {
    public var hasSignatures: Bool { signatureFieldsCache.contains { $0.value != nil } }
    /// Signature fields that are present but still empty.
    public var emptySignatureFields: [SignatureField] { signatureFieldsCache.filter { $0.value == nil } }
}

public enum Signatures {
    static func fields(_ f: PDFFile) -> [SignatureField] { fields(root: f.catalog, resolve: f.resolve) }

    static func fields(root: PDFDict, resolve: (PDFObject?) -> PDFObject?) -> [SignatureField] {
        var out: [SignatureField] = []
        var seen = Set<Int>()
        func walk(_ o: PDFObject, _ prefix: String, _ type: String?) {
            guard let r = o.refValue, seen.insert(r.num).inserted, let d = resolve(o)?.dictValue else { return }
            let t = resolve(d["T"])?.textValue
            let name = [prefix.nonEmpty, t].compactMap { $0 }.joined(separator: ".")
            let ft = resolve(d["FT"])?.nameValue ?? type
            let kids = resolve(d["Kids"])?.arrayValue ?? []
            let sub = kids.filter { resolve($0)?.dictValue?["T"] != nil }
            if !sub.isEmpty {
                sub.forEach { walk($0, name, ft) }
                return
            }
            let v = resolve(d["V"])
            out.append(
                SignatureField(
                    ref: r, name: name, type: ft ?? "", value: v == nil ? nil : d["V"],
                    widgets: d["Subtype"] != nil ? [r] : kids.compactMap(\.refValue)))
        }
        resolve(resolve(root["AcroForm"])?.dictValue?["Fields"])?.arrayValue?.forEach { walk($0, "", nil) }
        return out
    }

    // MARK: - Verification

    public static func verify(_ f: PDFFile, network: Bool = false) -> [SignatureInfo] {
        let revs = f.revisions
        let docMDP = f.resolve(f.catalog["Perms"])?.dictValue?["DocMDP"]?.refValue?.num
        let dss = f.resolve(f.catalog["DSS"])?.dictValue
        var out: [SignatureInfo] = []
        var pageOf: [Int: Int] = [:]
        for (i, p) in f.pages.enumerated() {
            f.resolve(p.dict["Annots"])?.arrayValue?.forEach { if let r = $0.refValue { pageOf[r.num] = i } }
        }

        for field in f.signatureFieldsCache {
            guard let d = f.resolve(field.value)?.dictValue else { continue }
            let br = f.resolve(d["ByteRange"])?.arrayValue?.map { f.resolve($0)?.intValue ?? -1 } ?? []
            let contents = f.resolve(d["Contents"])?.stringData ?? Data()
            func text(_ k: String) -> String? { f.resolve(d[k])?.textValue?.nonEmpty }
            let sub = f.resolve(d["SubFilter"])?.nameValue ?? ""
            let widget = field.widgets.first.flatMap { f.object($0.num)?.dictValue }
            let r = (f.resolve(widget?["Rect"])?.arrayValue ?? []).compactMap(\.doubleValue)
            var s = SignatureInfo(
                id: field.ref.num, fieldName: field.name, page: field.widgets.first.flatMap { pageOf[$0.num] },
                rect: r.count == 4
                    ? CGRect(x: min(r[0], r[2]), y: min(r[1], r[3]), width: abs(r[2] - r[0]), height: abs(r[3] - r[1])) : .zero,
                subFilter: sub, byteRange: br, coverage: .broken, integrity: .unsupported(L("Unreadable signature")),
                trust: .untrusted(L("Unknown signer")), contents: contents)
            s.name = text("Name")
            s.reason = text("Reason")
            s.location = text("Location")
            s.contact = text("ContactInfo")
            s.claimedDate = text("M").flatMap(PDFDate.init)
            let build = f.resolve(f.resolve(d["Prop_Build"])?.dictValue?["App"])?.dictValue
            s.application = f.resolve(build?["Name"])?.nameValue ?? f.resolve(build?["Name"])?.textValue
            for ref in f.resolve(d["Reference"])?.arrayValue ?? [] {
                guard let rd = f.resolve(ref)?.dictValue, f.resolve(rd["TransformMethod"])?.nameValue == "DocMDP" else {
                    continue
                }
                if docMDP == nil || docMDP == field.value?.refValue?.num {
                    s.certification = Certification(
                        rawValue: f.resolve(f.resolve(rd["TransformParams"])?.dictValue?["P"])?.intValue ?? 2)
                }
            }
            s.coverage = coverage(f, br, revs)
            if br.count == 4, br.allSatisfy({ $0 >= 0 }), br[0] + br[1] <= f.buf.count, br[2] + br[3] <= f.buf.count {
                check(
                    &s, d, signed: f.buf.slice(br[0], br[0] + br[1]) + f.buf.slice(br[2], br[2] + br[3]), f: f, network: network)
            }
            if case .revision(let n) = s.coverage {
                s.changesAfter = merge(revs.filter { $0.number > n }.flatMap { changes(in: f, revision: $0.number) })
            }
            if let dss, let c = s.signer, s.chain.count > 1 || c.isSelfSigned {
                let certs = Set(
                    (f.resolve(dss["Certs"])?.arrayValue ?? []).compactMap { f.resolve($0)?.streamValue.flatMap(f.decoded) })
                let proof = ["OCSPs", "CRLs"].contains { !(f.resolve(dss[$0])?.arrayValue ?? []).isEmpty }
                s.hasLTV = proof && certs.contains(c.der)
            }
            out.append(s)
        }
        return out.sorted { $0.signedEnd < $1.signedEnd }
    }

    /// The range must start at 0 and leave out exactly the hexadecimal signature string.
    private static func coverage(_ f: PDFFile, _ br: [Int], _ revs: [PDFFile.Revision]) -> SignatureInfo.Coverage {
        guard br.count == 4, br[0] == 0, br[1] > 0, br[2] > br[1], br[3] >= 0 else { return .broken }
        let end = br[2] + br[3]
        guard end <= f.buf.count, f.buf.at(br[1]) == 0x3C, f.buf.at(br[2] - 1) == 0x3E,
            (br[1] + 1..<br[2] - 1).allSatisfy({ hexNibble(f.buf.p[$0]) != nil || isPDFSpace(f.buf.p[$0]) })
        else { return .broken }
        if f.buf.slice(end, f.buf.count).allSatisfy(isPDFSpace) { return .wholeFile }
        // Tolerate a line ending between signature and revision
        if let r = revs.first(where: { abs($0.end - end) <= 2 }) { return .revision(r.number) }
        return .broken
    }

    private static func check(_ s: inout SignatureInfo, _ d: PDFDict, signed: Data, f: PDFFile, network: Bool) {
        if s.subFilter == "adbe.x509.rsa_sha1" {
            let raw = f.resolve(d["Cert"])
            let ders = raw?.stringData.map { [$0] } ?? raw?.arrayValue?.compactMap { f.resolve($0)?.stringData } ?? []
            let certs = ders.compactMap(Certificate.init)
            guard let c = certs.first, let key = c.publicKey, let sig = ASN1(s.contents)?.octets else { return }
            s.signer = c
            s.hash = .sha1
            s.algorithm = L("RSA with SHA-1")
            s.embeddedCertificates = certs
            s.integrity =
                SignatureAlgorithm.verify(key, (.pkcs1, .sha1), digest: Hash.sha1(signed), signature: sig) ? .valid : .modified
            (s.trust, s.chain) = Trust.evaluate(c, intermediates: certs, at: s.claimedDate?.date ?? Date(), network: network)
            return
        }
        guard let m = CMSMessage(s.contents), let g = m.signers.first else { return }
        s.contents = m.der
        s.embeddedCertificates = m.certificates
        if s.subFilter == "ETSI.RFC3161" {
            s.isTimestamp = true
            guard let t = CMSMessage.timestamp(m.der, over: { $0.digest(signed) }) else { return }
            s.timestamp = t
            s.signer = t.authority
            s.integrity = t.integrity
            s.trust = t.trust
            s.chain = t.chain
            s.hash = t.hash
            return
        }
        s.signer = g.certificate
        s.hash = g.digestAlgorithm
        s.signingTime = g.signingTime
        s.algorithm = g.algorithm.map { a, h in (a == .ecdsa ? "ECDSA" : a == .pss ? "RSA-PSS" : "RSA") + " with " + h.rawValue }
        if let h = g.digestAlgorithm {
            if s.subFilter == "adbe.pkcs7.sha1" {
                s.integrity =
                    m.content == Hash.sha1(signed)
                    ? g.verify(contentDigest: h.digest(m.content ?? Data()), contentType: m.contentType) : .modified
            } else {
                s.integrity = g.verify(contentDigest: h.digest(signed), contentType: m.contentType)
            }
        } else {
            s.integrity = .unsupported(L("Unknown hash algorithm"))
        }
        if let t = g.unsigned(OID.timestampToken) { s.timestamp = CMSMessage.timestamp(t.full) { $0.digest(g.signature) } }
        if let c = g.certificate {
            let when =
                (s.timestamp?.integrity == .valid ? s.timestamp?.date : nil) ?? s.signingTime ?? s.claimedDate?.date ?? Date()
            (s.trust, s.chain) = Trust.evaluate(c, intermediates: m.certificates, at: when, network: network)
        }
    }

    // MARK: - Differences between revisions

    private static func merge(_ c: [RevisionChange]) -> [RevisionChange] {
        var out: [RevisionChange] = []
        for x in c {
            if let i = out.firstIndex(where: { $0.label == x.label }) {
                out[i].objects = Array(Set(out[i].objects + x.objects)).sorted()
            } else {
                out.append(x)
            }
        }
        return out
    }

    public static func changes(in f: PDFFile, revision n: Int) -> [RevisionChange] {
        guard n > 1, let rev = f.revisions.first(where: { $0.number == n }), let cd = f.data(ofRevision: n),
            let pd = f.data(ofRevision: n - 1),
            let cur = try? PDFFile(data: cd), let old = try? PDFFile(data: pd)
        else { return [] }
        var out: [RevisionChange] = []
        func add(_ k: RevisionChange.Kind, _ l: String, _ o: Int) { out.append(RevisionChange(kind: k, label: l, objects: [o])) }
        var pageIndex: [Int: Int] = [:]
        var contents = Set<Int>()
        for (i, p) in cur.pages.enumerated() { pageIndex[p.ref.num] = i }
        for p in old.pages {
            p.dict["Contents"]?.forEachRef { r in
                contents.insert(r.num)
                old.object(r.num)?.arrayValue?.forEach { if let x = $0.refValue { contents.insert(x.num) } }
            }
        }
        if old.pages.count != cur.pages.count {
            add(
                .content, L("Page count: from \(old.pages.count) to \(cur.pages.count)"), cur.catalog["Pages"]?.refValue?.num ?? 0
            )
        }
        let meta = cur.catalog["Metadata"]?.refValue?.num
        let info = cur.trailer["Info"]?.refValue?.num
        let acro = cur.catalog["AcroForm"]?.refValue?.num
        var dss = Set<Int>()
        cur.catalog["DSS"]?.forEachRef { r in
            dss.insert(r.num)
            cur.object(r.num)?.forEachRef { x in
                dss.insert(x.num)
                cur.object(x.num)?.forEachRef { dss.insert($0.num) }
            }
        }
        func diff(_ a: PDFDict, _ b: PDFDict) -> [String] { Array(Set((a.keys + b.keys).filter { a[$0] != b[$0] })).sorted() }

        for num in rev.changedObjects {
            guard let new = cur.object(num) else { continue }
            let was = old.object(num)
            if new == was { continue }
            let d = new.dictValue ?? PDFDict()
            let type = d["Type"]?.nameValue
            let sub = d["Subtype"]?.nameValue
            if type == "XRef" || type == "ObjStm" { continue }
            if num == meta || type == "Metadata" {
                add(.metadata, L("XMP metadata"), num)
            } else if num == info {
                add(.metadata, L("Info dictionary"), num)
            } else if num == cur.trailer["Root"]?.refValue?.num {
                let keys = diff(was?.dictValue ?? PDFDict(), d).filter {
                    !["AcroForm", "DSS", "Perms", "Metadata", "Extensions"].contains($0)
                }
                if !keys.isEmpty {
                    add(
                        keys == ["Pages"] || keys.contains("OCProperties") ? .content : .structure,
                        L("Catalog: \(keys.joined(separator: ", "))"), num)
                }
            } else if let i = pageIndex[num] {
                let keys = diff(was?.dictValue ?? PDFDict(), d)
                if keys == ["Annots"] {
                    add(.annotation, L("Annotations on page \(i + 1)"), num)
                } else if Set(keys).isSubset(of: ["Annots", "Metadata", "PieceInfo", "LastModified", "Tabs"]) {
                    add(.structure, L("Attributes of page \(i + 1)"), num)
                } else {
                    add(.content, L("Page \(i + 1): \(keys.joined(separator: ", "))"), num)
                }
            } else if d["ByteRange"] != nil {
                add(.signature, type == "DocTimeStamp" ? L("Timestamp") : L("New signature"), num)
            } else if num == acro || dss.contains(num) {
                add(num == acro ? .form : .validation, num == acro ? L("Interactive form") : L("Long-term validation data"), num)
            } else if d["FT"] != nil || sub == "Widget" {
                add(
                    d["FT"]?.nameValue == "Sig" ? .signature : .form,
                    d["FT"]?.nameValue == "Sig" ? L("Signature field") : L("Form fields"), num)
            } else if d["Rect"] != nil, sub != nil {
                add(.annotation, L("Comments"), num)
            } else if contents.contains(num) {
                add(.content, L("Page content rewritten"), num)
            } else if was != nil, sub == "Image" || type == "Font" {
                add(.content, sub == "Image" ? L("Images replaced") : L("Fonts replaced"), num)
            } else {
                add(.structure, L("Other objects"), num)
            }
        }
        return merge(out)
    }

    // MARK: - Removal

    /// Removes every signature and its stamp. Empty fields stay.
    static func removeAll(from ed: PDFEditor) {
        var cat = ed.catalog
        let signed = fields(root: cat, resolve: ed.resolve).filter { $0.type == "Sig" && $0.value != nil }
        let dead = Set(signed.flatMap { [$0.ref.num] + $0.widgets.map(\.num) })
        for p in ed.base.pages {
            guard var d = ed.object(p.ref.num)?.dictValue, let a = ed.resolve(d["Annots"])?.arrayValue else { continue }
            let kept = a.filter { !dead.contains($0.refValue?.num ?? -1) }
            if kept.count != a.count {
                d["Annots"] = kept.isEmpty ? nil : .array(kept)
                ed.set(p.ref.num, .dict(d))
            }
        }
        func prune(_ a: [PDFObject]) -> [PDFObject] {
            a.filter { o in
                guard let r = o.refValue else { return true }
                if dead.contains(r.num) { return false }
                if var d = ed.object(r.num)?.dictValue, let k = ed.resolve(d["Kids"])?.arrayValue {
                    let n = prune(k)
                    if n.count != k.count {
                        d["Kids"] = .array(n)
                        ed.set(r.num, .dict(d))
                        return !n.isEmpty
                    }
                }
                return true
            }
        }
        var empty = false
        ed.updateDict(in: &cat, key: "AcroForm") { a in
            let left = prune(ed.resolve(a["Fields"])?.arrayValue ?? [])
            a["Fields"] = .array(left)
            a["SigFlags"] = nil
            empty = left.isEmpty
        }
        if empty { cat["AcroForm"] = nil }
        cat["Perms"] = nil
        cat["DSS"] = nil
        ed.catalog = cat
    }
}

// MARK: - Signing

public struct SignatureAppearance: Sendable {
    public var page: Int
    /// Stamp rectangle in the user space of the PDF page.
    public var rect: CGRect
    public var lines: [String]
    public var title: String
    public var image: Data?
    public var border: Bool
    public init(page: Int, rect: CGRect, title: String, lines: [String], image: Data? = nil, border: Bool = true) {
        self.page = page
        self.rect = rect
        self.title = title
        self.lines = lines
        self.image = image
        self.border = border
    }
}

public struct TimestampServer: Sendable, Hashable {
    public var url: URL
    public var user = "", password = ""
    public init(url: URL, user: String = "", password: String = "") {
        self.url = url
        self.user = user
        self.password = password
    }
    public static let presets: [(name: String, url: String)] = [
        ("DigiCert", "http://timestamp.digicert.com"), ("Sectigo", "http://timestamp.sectigo.com"),
        ("GlobalSign", "http://timestamp.globalsign.com/tsa/r6advanced1"), ("FreeTSA", "https://freetsa.org/tsr"),
        ("Apple", "http://timestamp.apple.com/ts01"),
    ]
}

public struct SigningOptions: Sendable {
    public var credential: SigningCredential
    public var reason = "", location = "", contact = ""
    public var date = PDFDate.now()
    public var hash = HashAlgorithm.sha256
    public var certification: Certification?
    public var appearance: SignatureAppearance?
    /// Existing field to fill instead of creating a new one.
    public var existingField: Int?
    public var timestamp: TimestampServer?
    public init(credential: SigningCredential) { self.credential = credential }
}

extension Signatures {
    public static func sign(_ data: Data, password: String = "", options o: SigningOptions) async throws -> Data {
        let f = try PDFFile(data: data, password: password)
        let ed = PDFEditor(f)
        var sig: PDFDict = [
            "Type": .name("Sig"), "Filter": .name("Adobe.PPKLite"), "SubFilter": .name("ETSI.CAdES.detached"),
            "Name": .text(o.credential.certificate.commonName), "M": .string(Data(o.date.pdfString.utf8), hex: false),
        ]
        if !o.reason.isEmpty { sig["Reason"] = .text(o.reason) }
        if !o.location.isEmpty { sig["Location"] = .text(o.location) }
        if !o.contact.isEmpty { sig["ContactInfo"] = .text(o.contact) }
        sig["Prop_Build"] = .dict(["App": .dict(["Name": .name("PDF Inspector")])])
        let certifies = o.certification != nil && !f.hasSignatures
        if certifies {
            sig["Reference"] = .array([
                .dict([
                    "Type": .name("SigRef"), "TransformMethod": .name("DocMDP"),
                    "TransformParams": .dict([
                        "Type": .name("TransformParams"), "P": .int(o.certification!.rawValue), "V": .name("1.2"),
                    ]),
                ])
            ])
        }
        let size =
            ([o.credential.certificate] + o.credential.chain).reduce(4096) { $0 + $1.der.count }
            + (o.timestamp == nil ? 0 : 20480)
        return try await place(
            ed, sig: sig, size: size, name: "Signature", appearance: o.appearance, existing: o.existingField, certify: certifies
        ) { digest in
            try await CMSMessage.sign(
                digest: digest(o.hash), hash: o.hash, credential: o.credential,
                timestamp: o.timestamp.map { t in
                    { try await TimestampClient.token(for: $0, server: t) }
                })
        }
    }

    /// Applies a timestamp to the whole document (PAdES DocTimeStamp).
    public static func timestamp(_ data: Data, password: String = "", server: TimestampServer) async throws -> Data {
        let ed = PDFEditor(try PDFFile(data: data, password: password))
        let sig: PDFDict = ["Type": .name("DocTimeStamp"), "Filter": .name("Adobe.PPKLite"), "SubFilter": .name("ETSI.RFC3161")]
        return try await place(ed, sig: sig, size: 20480, name: "Timestamp", appearance: nil, existing: nil, certify: false) {
            digest in
            try await TimestampClient.token(digest: digest(.sha256), server: server)
        }
    }

    private static func place(
        _ ed: PDFEditor, sig base: PDFDict, size: Int, name: String, appearance: SignatureAppearance?, existing: Int?,
        certify: Bool, build: ((HashAlgorithm) -> Data) async throws -> Data
    ) async throws -> Data {
        let f = ed.base
        guard !f.pages.isEmpty else { throw PDFError.signing(L("The document has no pages.")) }
        var sig = base
        let hole = 9_999_999_999
        sig["ByteRange"] = .array([.int(0), .int(hole), .int(hole), .int(hole)])
        sig["Contents"] = .string(Data(count: size), hex: true)
        let sigRef = ed.add(.dict(sig))
        let pageIndex = min(max(0, appearance?.page ?? 0), f.pages.count - 1)
        let page = f.pages[pageIndex]

        if let existing, var d = ed.object(existing)?.dictValue {
            d["V"] = .ref(sigRef)
            if let a = appearance {
                let r = (f.resolve(d["Rect"])?.arrayValue ?? []).compactMap(\.doubleValue)
                if r.count == 4, abs(r[2] - r[0]) > 1 {
                    var fitted = a
                    fitted.rect = CGRect(
                        x: min(r[0], r[2]), y: min(r[1], r[3]), width: abs(r[2] - r[0]), height: abs(r[3] - r[1]))
                    d["AP"] = .dict(["N": .ref(try AppearanceBuilder.form(fitted, rotation: 0, in: ed))])
                }
            }
            ed.set(existing, .dict(d))
        } else {
            let taken = Set(fields(f).map(\.name))
            var n = 1
            while taken.contains("\(name)\(n)") { n += 1 }
            var w: PDFDict = [
                "Type": .name("Annot"), "Subtype": .name("Widget"), "FT": .name("Sig"), "T": .text("\(name)\(n)"),
                "V": .ref(sigRef), "P": .ref(page.ref), "F": .int(132), "Rect": .array([.int(0), .int(0), .int(0), .int(0)]),
            ]
            if let a = appearance {
                w["Rect"] = .array([a.rect.minX, a.rect.minY, a.rect.maxX, a.rect.maxY].map { .real($0) })
                w["AP"] = .dict([
                    "N": .ref(try AppearanceBuilder.form(a, rotation: f.resolve(page.dict["Rotate"])?.intValue ?? 0, in: ed))
                ])
            }
            let wRef = PDFObject.ref(ed.add(.dict(w)))
            var pd = ed.object(page.ref.num)?.dictValue ?? page.dict
            let annots = PDFObject.array((ed.resolve(pd["Annots"])?.arrayValue ?? []) + [wRef])
            if let r = pd["Annots"]?.refValue {
                ed.set(r.num, annots)
            } else {
                pd["Annots"] = annots
                ed.set(page.ref.num, .dict(pd))
            }
            var cat = ed.catalog
            ed.updateDict(in: &cat, key: "AcroForm") { a in
                let list = PDFObject.array((ed.resolve(a["Fields"])?.arrayValue ?? []) + [wRef])
                if let r = a["Fields"]?.refValue { ed.set(r.num, list) } else { a["Fields"] = list }
                a["SigFlags"] = .int(3)
            }
            ed.catalog = cat
        }
        if certify {
            var cat = ed.catalog
            ed.updateDict(in: &cat, key: "Perms") { $0["DocMDP"] = .ref(sigRef) }
            ed.catalog = cat
        }

        let out = ed.incremental()
        var data = out.data
        guard let at = out.offsets[sigRef.num] else { throw PDFError.signing(L("The signature could not be written.")) }
        let window = data.sub(at, min(data.count, at + size * 2 + 8192))
        let marker = Data("/Contents <".utf8)
        let holeText = "[0 \(hole) \(hole) \(hole)]"
        guard let c = window.range(of: marker), let b = window.range(of: Data(holeText.utf8)) else {
            throw PDFError.signing(L("The signature could not be written."))
        }
        let open = at + c.upperBound - 1
        let close = open + size * 2 + 2
        let range = "[0 \(open) \(close) \(data.count - close)]"
        data.replaceSubrange(
            (at + b.lowerBound)..<(at + b.upperBound),
            with: Data(range.padding(toLength: holeText.count, withPad: " ", startingAt: 0).utf8))
        let signed = data.sub(0, open) + data.sub(close, data.count)
        let cms = try await build { $0.digest(signed) }
        guard cms.count <= size else { throw PDFError.signing(L("The signature is larger than the space reserved for it.")) }
        data.replaceSubrange((open + 1)..<(open + 1 + cms.count * 2), with: Data(cms.hexString.utf8))
        return data
    }
}
