import Foundation

public struct InfoEntry: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable, Identifiable {
        case text, date, name, raw
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .text: L("Text")
            case .date: L("Date")
            case .name: L("Name")
            case .raw: L("PDF value")
            }
        }
    }
    public var id = UUID()
    public var key: String
    public var kind: Kind
    /// Text, PDF date, name or raw PDF object, depending on `kind`.
    public var text: String

    public init(key: String, kind: Kind, text: String) {
        self.key = key
        self.kind = kind
        self.text = text
    }

    init(key: String, object: PDFObject) {
        self.key = key
        switch object {
        case .string(let d, _):
            text = PDFText.decode(d)
            let named = key.hasSuffix("Date") || key.hasSuffix("Modified")
            kind = (text.hasPrefix("D:") || named) && PDFDate(text) != nil ? .date : .text
        case .name(let n):
            kind = .name
            text = n
        default:
            kind = .raw
            text = PDFSyntax.pretty(object)
        }
    }

    var object: PDFObject? {
        switch kind {
        case .text: .text(text)
        case .date: .string(Data(text.utf8), hex: false)
        case .name: text.isEmpty ? nil : .name(text)
        case .raw: try? PDFSyntax.parse(text)
        }
    }

    public var isValid: Bool {
        switch kind {
        case .date: PDFDate(text) != nil
        case .raw: (try? PDFSyntax.parse(text)) != nil
        default: true
        }
    }

    public static let standardKeys = [
        "Title", "Author", "Subject", "Keywords", "Creator", "Producer", "CreationDate", "ModDate", "Trapped",
    ]
    public static let labels = [
        "Title": L("Title"), "Author": L("Author"), "Subject": L("Subject"), "Keywords": L("Keywords"),
        "Creator": L("Application"),
        "Producer": L("PDF producer"), "CreationDate": L("Creation date"), "ModDate": L("Modification date"),
        "Trapped": "Trapping",
    ]
}

public struct PageLabelRange: Identifiable, Equatable, Sendable {
    public enum Style: String, Sendable, CaseIterable, Identifiable {
        case none = ""
        case decimal = "D"
        case romanUpper = "R"
        case romanLower = "r"
        case alphaUpper = "A"
        case alphaLower = "a"
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .none: L("Prefix only")
            case .decimal: "1, 2, 3"
            case .romanUpper: "I, II, III"
            case .romanLower: "i, ii, iii"
            case .alphaUpper: "A, B, C"
            case .alphaLower: "a, b, c"
            }
        }
    }
    public var id = UUID()
    /// Zero-based index of the first page.
    public var start: Int
    public var style: Style
    public var prefix: String
    public var first: Int
    public init(start: Int, style: Style, prefix: String = "", first: Int = 1) {
        self.start = start
        self.style = style
        self.prefix = prefix
        self.first = first
    }

    public func label(for page: Int) -> String {
        let n = max(1, first + page - start)
        return prefix
            + {
                switch style {
                case .none: ""
                case .decimal: String(n)
                case .romanUpper: Self.roman(n)
                case .romanLower: Self.roman(n).lowercased()
                case .alphaUpper: Self.alpha(n)
                case .alphaLower: Self.alpha(n).lowercased()
                }
            }()
    }
    private static func alpha(_ n: Int) -> String {
        String(repeating: Character(Unicode.Scalar(UInt8(65 + (n - 1) % 26))), count: min((n - 1) / 26 + 1, 64))
    }
    private static func roman(_ n: Int) -> String {
        var n = n
        var s = ""
        for (v, r) in [
            (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"), (40, "XL"), (10, "X"),
            (9, "IX"), (5, "V"), (4, "IV"), (1, "I"),
        ] {
            while n >= v {
                s += r
                n -= v
            }
        }
        return s
    }
}

public struct Attachment: Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var desc: String
    public var mime: String
    public var relationship: String
    public var creation: PDFDate?
    public var modified: PDFDate?
    public var size: Int
    /// Set only for attachments added in this session.
    public var newData: Data?
    /// Zero-based page index when the attachment is an annotation.
    public var page: Int?
    var key: Data?
    var spec: PDFObject?
    var annotation: Int?

    public static let relationships = [
        "Unspecified", "Source", "Data", "Alternative", "Supplement", "EncryptedPayload", "FormData", "Schema",
    ]
    public static func relationshipLabel(_ r: String) -> String {
        [
            "Unspecified": L("Unspecified"), "Source": L("Source"), "Data": L("Data"), "Alternative": L("Alternative"),
            "Supplement": L("Supplement"),
            "EncryptedPayload": L("Encrypted payload"), "FormData": L("Form data"), "Schema": "Schema",
        ][r] ?? r
    }

    public init(name: String, data: Data, mime: String, creation: PDFDate?, modified: PDFDate?) {
        self.name = name
        desc = ""
        self.mime = mime
        relationship = "Unspecified"
        self.creation = creation
        self.modified = modified
        size = data.count
        newData = data
    }

    init?(file: PDFFile, key: Data?, spec: PDFObject, page: Int? = nil, annotation: Int? = nil) {
        guard let d = file.resolve(spec)?.dictValue, let ef = file.resolve(d["EF"])?.dictValue,
            let s = file.resolve(ef["UF"] ?? ef["F"] ?? ef.pairs.first?.value)?.streamValue
        else { return nil }
        self.key = key
        self.spec = spec
        self.page = page
        self.annotation = annotation
        name = file.resolve(d["UF"])?.textValue ?? file.resolve(d["F"])?.textValue ?? key.map(PDFText.decode) ?? L("attachment")
        desc = file.resolve(d["Desc"])?.textValue ?? ""
        relationship = file.resolve(d["AFRelationship"])?.nameValue ?? "Unspecified"
        mime = file.resolve(s.dict["Subtype"])?.nameValue ?? ""
        let p = file.resolve(s.dict["Params"])?.dictValue
        creation = file.resolve(p?["CreationDate"])?.textValue.flatMap(PDFDate.init)
        modified = file.resolve(p?["ModDate"])?.textValue.flatMap(PDFDate.init)
        size = file.resolve(p?["Size"])?.intValue ?? s.raw.count
    }

    public func contents(in file: PDFFile) -> Data? {
        if let newData { return newData }
        guard let ef = file.resolve(file.resolve(spec)?.dictValue?["EF"])?.dictValue,
            let s = file.resolve(ef["UF"] ?? ef["F"] ?? ef.pairs.first?.value)?.streamValue
        else { return nil }
        return file.decoded(s) ?? s.raw
    }
}

public struct EncryptionState: Equatable, Sendable {
    public enum Mode: Sendable { case keep, none, set }
    public var mode = Mode.keep
    public var algorithm = EncryptionAlgorithm.aes256
    public var userPassword = ""
    public var ownerPassword = ""
    public var permissions = PDFPermissions.all
    public var encryptMetadata = true
    public init() {}
}

public enum CleanupItem: String, CaseIterable, Identifiable, Sendable {
    case javascript, objectMetadata, imageExif, annotationAuthors, attachments, pieceInfo, thumbnails, webCapture
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .javascript: L("JavaScript and automatic actions")
        case .objectMetadata: L("Page, image and font metadata")
        case .imageExif: L("EXIF, GPS and IPTC in JPEG photos")
        case .annotationAuthors: L("Comment authors and dates")
        case .attachments: L("Attached files")
        case .pieceInfo: L("Private application data")
        case .thumbnails: L("Embedded thumbnails")
        case .webCapture: L("Web origin of pages")
        }
    }
    public var detail: String {
        switch self {
        case .javascript: L("Scripts that run on opening, on pages or in forms.")
        case .objectMetadata: L("XMP packets hidden inside individual objects.")
        case .imageExif: L("Camera model, location and author. Pixels do not change.")
        case .annotationAuthors: L("Who commented and when.")
        case .attachments: L("Every file embedded in the document.")
        case .pieceInfo: L("Information left behind by Illustrator, InDesign, Word and similar apps.")
        case .thumbnails: L("Previews that may show outdated versions of the pages.")
        case .webCapture: L("Addresses of the sites the PDF was captured from.")
        }
    }
}

/// Everything editable in a document, as a comparable value. Undo and redo are plain copies.
public struct DocumentState: Equatable, Sendable {
    public var info: [InfoEntry] = []
    public var xmp: XMPPacket?
    /// XMP that is present but unreadable and has to be fixed as text.
    public var xmpBroken: String?
    /// Lang, PageLayout, PageMode, OpenAction, URI.
    public var catalog = PDFDict()
    public var viewer = PDFDict()
    public var markInfo = PDFDict()
    public var version = "1.7"
    public var documentID: [Data] = []
    public var labels: [PageLabelRange] = []
    public var attachments: [Attachment] = []
    /// Edited page attributes by object number (`.null` means removed).
    public var pages: [Int: PDFDict] = [:]
    /// Objects rewritten by hand in the structure explorer.
    public var objects: [Int: PDFObject] = [:]
    public var cleanup: Set<CleanupItem> = []
    public var encryption = EncryptionState()

    public init() {}

    static let catalogKeys = ["Lang", "PageLayout", "PageMode", "OpenAction", "URI"]

    public init(file f: PDFFile) {
        info = f.info.pairs.map { InfoEntry(key: $0.key, object: f.resolve($0.value) ?? .null) }
        let cat = f.catalog
        if let s = f.resolve(cat["Metadata"])?.streamValue, let d = f.decoded(s) {
            do { xmp = try XMPPacket(data: d) } catch { xmpBroken = String(decoding: d, as: UTF8.self) }
        }
        for k in Self.catalogKeys { if let v = f.resolve(cat[k]) { catalog[k] = v } }
        func flat(_ k: String) -> PDFDict {
            PDFDict((f.resolve(cat[k])?.dictValue ?? PDFDict()).pairs.compactMap { p in f.resolve(p.value).map { (p.key, $0) } })
        }
        viewer = flat("ViewerPreferences")
        markInfo = flat("MarkInfo")
        version = f.version
        documentID = f.resolve(f.trailer["ID"])?.arrayValue?.compactMap { f.resolve($0)?.stringData } ?? []
        labels = f.numberTree(cat["PageLabels"]).compactMap { n, v in
            guard let d = f.resolve(v)?.dictValue else { return nil }
            return PageLabelRange(
                start: n, style: .init(rawValue: f.resolve(d["S"])?.nameValue ?? "") ?? .none,
                prefix: f.resolve(d["P"])?.textValue ?? "", first: f.resolve(d["St"])?.intValue ?? 1)
        }
        attachments = f.nameTree(f.resolve(cat["Names"])?.dictValue?["EmbeddedFiles"]).compactMap {
            Attachment(file: f, key: $0.key, spec: $0.value)
        }
        encryption.permissions = f.permissions ?? .all
        if let a = f.encryptionAlgorithm, !a.isWeak { encryption.algorithm = a }
    }

    // MARK: Info

    public func infoText(_ key: String) -> String? { info.last { $0.key == key }?.text }
    public func infoDate(_ key: String) -> PDFDate? { infoText(key).flatMap(PDFDate.init) }

    public mutating func setInfo(_ key: String, _ text: String?, kind: InfoEntry.Kind = .text) {
        guard let text, !text.isEmpty else {
            info.removeAll { $0.key == key }
            return
        }
        if let i = info.lastIndex(where: { $0.key == key }) {
            info[i].text = text
            info[i].kind = kind
        } else {
            let order = InfoEntry.standardKeys
            let rank = order.firstIndex(of: key) ?? .max
            let at = info.firstIndex { (order.firstIndex(of: $0.key) ?? .max) > rank } ?? info.count
            info.insert(InfoEntry(key: key, kind: kind, text: text), at: at)
        }
    }

    // MARK: Unified Info and XMP fields

    public enum Field: String, CaseIterable, Identifiable, Sendable {
        case title, author, subject, keywords, creator, producer, created, modified, trapped
        public var id: String { rawValue }
        public var infoKey: String { InfoEntry.standardKeys[Self.allCases.firstIndex(of: self)!] }
        public var xmp: (ns: String, name: String) {
            switch self {
            case .title: (NS.dc, "title")
            case .author: (NS.dc, "creator")
            case .subject: (NS.dc, "description")
            case .keywords: (NS.pdf, "Keywords")
            case .creator: (NS.xmp, "CreatorTool")
            case .producer: (NS.pdf, "Producer")
            case .created: (NS.xmp, "CreateDate")
            case .modified: (NS.xmp, "ModifyDate")
            case .trapped: (NS.pdf, "Trapped")
            }
        }
        public var isDate: Bool { self == .created || self == .modified }
        public var label: String { InfoEntry.labels[infoKey]! }
    }

    public func xmpText(_ f: Field) -> String? {
        let v = xmp?.string(f.xmp.ns, f.xmp.name)
        return f == .keywords && v == nil ? xmp?.string(NS.dc, "subject") : v
    }

    public func text(_ f: Field) -> String { infoText(f.infoKey) ?? xmpText(f) ?? "" }
    public func date(_ f: Field) -> PDFDate? { infoDate(f.infoKey) ?? xmpText(f).flatMap(PDFDate.init) }

    public mutating func set(_ f: Field, _ value: String) {
        if f == .trapped { setInfo("Trapped", value, kind: .name) } else { setInfo(f.infoKey, value) }
        guard xmp != nil else { return }
        xmp!.set(f.xmp.ns, f.xmp.name, value)
        if f == .keywords, xmp![NS.dc, "subject"] != nil {
            xmp!.set(NS.dc, "subject", value.replacingOccurrences(of: ",", with: ";"))
        }
    }

    public mutating func set(_ f: Field, date: PDFDate?) {
        setInfo(f.infoKey, date?.pdfString, kind: .date)
        xmp?.set(f.xmp.ns, f.xmp.name, date?.isoString)
    }

    /// True when Info and XMP both hold the field but with different values.
    public func conflict(_ f: Field) -> Bool {
        guard xmp != nil, let a = infoText(f.infoKey), let b = xmpText(f) else { return false }
        if f.isDate {
            guard let x = PDFDate(a), let y = PDFDate(b) else { return a != b }
            return abs(x.date.timeIntervalSince(y.date)) >= 1
        }
        let norm: (String) -> String = {
            $0.split(whereSeparator: { ";,\n\r ".contains($0) }).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        }
        return norm(a) != norm(b)
    }

    public var conflicts: [Field] { Field.allCases.filter(conflict) }

    /// Creates or updates XMP from the Info dictionary.
    public mutating func syncXMPFromInfo() {
        if xmp == nil {
            xmp = XMPPacket()
            xmpBroken = nil
            xmp!.set(NS.dc, "format", "application/pdf")
        }
        for f in Field.allCases {
            if f.isDate { if let d = infoDate(f.infoKey) { set(f, date: d) } } else if let v = infoText(f.infoKey) { set(f, v) }
        }
    }

    public mutating func syncInfoFromXMP() {
        for f in Field.allCases {
            guard let v = xmpText(f) else { continue }
            if f.isDate {
                if let d = PDFDate(v) { setInfo(f.infoKey, d.pdfString, kind: .date) }
            } else {
                setInfo(f.infoKey, v, kind: f == .trapped ? .name : .text)
            }
        }
    }

    public mutating func removeAllMetadata() {
        info = []
        xmp = nil
        xmpBroken = nil
    }

    /// True for edits that cannot be appended and need a full rewrite.
    public func requiresRewrite(from o: DocumentState, file: PDFFile) -> Bool {
        !cleanup.isEmpty || encryption.mode != .keep || version.compare(file.version, options: .numeric) == .orderedAscending
    }
}

extension PDFFile {
    public var permissions: PDFPermissions? { security?.permissions }
    public var encryptionAlgorithm: EncryptionAlgorithm? { security?.algorithm }
    public var openedAsOwner: Bool { security?.openedAsOwner ?? true }
}
