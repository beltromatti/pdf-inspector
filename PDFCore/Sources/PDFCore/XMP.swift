import Foundation

public enum NS {
    public static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    public static let xml = "http://www.w3.org/XML/1998/namespace"
    public static let x = "adobe:ns:meta/"
    public static let dc = "http://purl.org/dc/elements/1.1/"
    public static let xmp = "http://ns.adobe.com/xap/1.0/"
    public static let xmpMM = "http://ns.adobe.com/xap/1.0/mm/"
    public static let xmpRights = "http://ns.adobe.com/xap/1.0/rights/"
    public static let pdf = "http://ns.adobe.com/pdf/1.3/"
    public static let pdfx = "http://ns.adobe.com/pdfx/1.3/"
    public static let pdfxid = "http://www.npes.org/pdfx/ns/id/"
    public static let pdfaid = "http://www.aiim.org/pdfa/ns/id/"
    public static let pdfuaid = "http://www.aiim.org/pdfua/ns/id/"
    public static let photoshop = "http://ns.adobe.com/photoshop/1.0/"
    public static let prism = "http://prismstandard.org/namespaces/basic/2.0/"
    public static let cc = "http://creativecommons.org/ns#"
    public static let stEvt = "http://ns.adobe.com/xap/1.0/sType/ResourceEvent#"
}

public struct XMPNode: Identifiable, Equatable, Sendable {
    public enum ArrayKind: String, Sendable, CaseIterable {
        case bag = "Bag"
        case seq = "Seq"
        case alt = "Alt"
    }
    public enum Value: Equatable, Sendable {
        case simple(String)
        case uri(String)
        case structure([XMPNode])
        case array(ArrayKind, [XMPNode])
    }
    public var id = UUID()
    public var ns: String
    public var prefix: String
    public var name: String
    public var lang: String?
    public var value: Value
    /// Other RDF qualifiers, kept as they are.
    public var qualifiers: [XMPNode] = []

    public init(ns: String, prefix: String, name: String, lang: String? = nil, value: Value) {
        self.ns = ns
        self.prefix = prefix
        self.name = name
        self.lang = lang
        self.value = value
    }
    static func item(_ v: Value, lang: String? = nil) -> XMPNode {
        XMPNode(ns: NS.rdf, prefix: "rdf", name: "li", lang: lang, value: v)
    }
    public static func text(_ s: String, lang: String? = nil) -> XMPNode { item(.simple(s), lang: lang) }

    public var qualifiedName: String { prefix.isEmpty ? name : "\(prefix):\(name)" }
    public var children: [XMPNode]? {
        get {
            switch value {
            case .structure(let c), .array(_, let c): c
            default: nil
            }
        }
        set {
            switch value {
            case .structure: value = .structure(newValue ?? [])
            case .array(let k, _): value = .array(k, newValue ?? [])
            default: break
            }
        }
    }
    public var text: String? {
        get {
            switch value {
            case .simple(let s), .uri(let s): s
            default: nil
            }
        }
        set { if case .uri = value { value = .uri(newValue ?? "") } else { value = .simple(newValue ?? "") } }
    }
}

public struct XMPPacket: Equatable, Sendable {
    public var about = ""
    public var toolkit: String?
    public var nodes: [XMPNode] = []

    public init() {}

    public init(data: Data) throws {
        var d = data
        while let l = d.last, l == 0 || isPDFSpace(l) { d.removeLast() }
        let doc: XMLDocument
        do { doc = try Self.load(d) } catch {
            // Packets surrounded by garbage: isolate the root element
            guard let s = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) else { throw error }
            var found: XMLDocument?
            for (open, close) in [("<x:xmpmeta", "</x:xmpmeta>"), ("<x:xapmeta", "</x:xapmeta>"), ("<rdf:RDF", "</rdf:RDF>")] {
                if let a = s.range(of: open), let b = s.range(of: close, options: .backwards), a.lowerBound < b.lowerBound,
                    let x = try? Self.load(Data(s[a.lowerBound..<b.upperBound].utf8))
                {
                    found = x
                    break
                }
            }
            guard let found else { throw PDFError.syntax(L("Invalid XML: \(error.localizedDescription)")) }
            doc = found
        }
        guard let root = doc.rootElement() else { throw PDFError.syntax(L("empty XMP")) }
        toolkit = root.attributes?.first { $0.localName == "xmptk" }?.stringValue
        guard let rdf = Self.findRDF(root) else { throw PDFError.syntax(L("missing rdf:RDF element")) }
        for desc in Self.elements(rdf) {
            for a in desc.attributes ?? [] {
                if a.uri == NS.rdf || a.localName == "about" {
                    if a.localName == "about" { about = a.stringValue ?? "" }
                    continue
                }
                if a.uri == NS.xml || (a.name ?? "").hasPrefix("xml") { continue }
                append(
                    XMPNode(ns: a.uri ?? "", prefix: a.prefix ?? "", name: a.localName ?? "", value: .simple(a.stringValue ?? ""))
                )
            }
            for e in Self.elements(desc) { append(Self.node(e)) }
        }
    }

    private static func load(_ d: Data) throws -> XMLDocument {
        try XMLDocument(data: d, options: [.nodeLoadExternalEntitiesNever, .nodePreserveCDATA])
    }

    private mutating func append(_ n: XMPNode) {
        if index(n.ns, n.name) == nil { nodes.append(n) }
    }

    private static func elements(_ e: XMLElement) -> [XMLElement] { (e.children ?? []).compactMap { $0 as? XMLElement } }

    private static func findRDF(_ e: XMLElement) -> XMLElement? {
        if e.localName == "RDF" { return e }
        for c in elements(e) { if let r = findRDF(c) { return r } }
        return nil
    }

    private static func node(_ e: XMLElement) -> XMPNode {
        var n = XMPNode(ns: e.uri ?? "", prefix: e.prefix ?? "", name: e.localName ?? "", value: .simple(""))
        var attrs: [XMPNode] = []
        var parseType: String?
        var resource: String?
        for a in e.attributes ?? [] {
            let local = a.localName ?? ""
            let v = a.stringValue ?? ""
            if a.name == "xml:lang" {
                n.lang = v
            } else if a.uri == NS.rdf {
                if local == "parseType" { parseType = v } else if local == "resource" { resource = v }
            } else if a.uri != NS.xml {
                attrs.append(XMPNode(ns: a.uri ?? "", prefix: a.prefix ?? "", name: local, value: .simple(v)))
            }
        }
        let kids = elements(e)
        if parseType == "Resource" {
            n.value = structure(attrs + kids.map(node), into: &n)
            return n
        }
        if let resource {
            n.value = .uri(resource)
            n.qualifiers = attrs
            return n
        }
        if let c = kids.first, c.uri == NS.rdf {
            if let k = XMPNode.ArrayKind(rawValue: c.localName ?? "") {
                n.value = .array(k, elements(c).map(node))
                n.qualifiers = attrs
                return n
            }
            if c.localName == "Description" {
                let inner = node(c)
                n.value = structure(attrs + (inner.children ?? []), into: &n)
                return n
            }
        }
        if e.localName == "Description", e.uri == NS.rdf {
            n.value = .structure(attrs + kids.map(node))
            return n
        }
        if !kids.isEmpty {
            n.value = .structure(attrs + kids.map(node))
        } else if !attrs.isEmpty, (e.stringValue ?? "").isEmpty {
            n.value = structure(attrs, into: &n)
        } else {
            n.value = .simple(e.stringValue ?? "")
            n.qualifiers = attrs
        }
        return n
    }

    /// A structure with `rdf:value` is really a value with qualifiers.
    private static func structure(_ fields: [XMPNode], into n: inout XMPNode) -> XMPNode.Value {
        if let v = fields.first(where: { $0.ns == NS.rdf && $0.name == "value" }) {
            n.qualifiers = fields.filter { $0.id != v.id }
            return v.value
        }
        return .structure(fields)
    }

    // MARK: Access

    public func index(_ ns: String, _ name: String) -> Int? { nodes.firstIndex { $0.ns == ns && $0.name == name } }
    public subscript(_ ns: String, _ name: String) -> XMPNode? { index(ns, name).map { nodes[$0] } }

    /// Text value: x-default for language alternatives, items joined by "; " for lists.
    public func string(_ ns: String, _ name: String) -> String? {
        guard let n = self[ns, name] else { return nil }
        switch n.value {
        case .simple(let s), .uri(let s): return s
        case .array(.alt, let items): return (items.first { $0.lang == "x-default" } ?? items.first)?.text
        case .array(_, let items): return items.compactMap(\.text).joined(separator: "; ")
        case .structure: return nil
        }
    }

    public mutating func remove(_ ns: String, _ name: String) { nodes.removeAll { $0.ns == ns && $0.name == name } }

    /// Writes a value in the shape its schema expects. An empty string or nil removes it.
    public mutating func set(_ ns: String, _ name: String, _ value: String?) {
        guard let value, !value.isEmpty else {
            remove(ns, name)
            return
        }
        let known = XMPSchema.property(ns, name)
        let existing = index(ns, name)
        var node =
            existing.map { nodes[$0] }
            ?? XMPNode(ns: ns, prefix: known?.prefix ?? XMPSchema.prefix(for: ns) ?? "ns1", name: name, value: .simple(""))
        let split = {
            value.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map {
                XMPNode.text($0)
            }
        }
        switch (node.value, known?.type) {
        case (.array(.alt, var items), _):
            let i = items.firstIndex { $0.lang == "x-default" } ?? (items.isEmpty ? nil : 0)
            if let i {
                let old = items[i].text
                // Also update translations that mirrored the default value
                for j in items.indices where j == i || items[j].text == old { items[j].text = value }
            } else {
                items = [.text(value, lang: "x-default")]
            }
            node.value = .array(.alt, items)
        case (.array(let k, _), _): node.value = .array(k, split())
        case (_, .langAlt?): node.value = .array(.alt, [.text(value, lang: "x-default")])
        case (_, .bag?): node.value = .array(.bag, split())
        case (_, .seq?): node.value = .array(.seq, split())
        default: node.text = value
        }
        if let existing { nodes[existing] = node } else { nodes.append(node) }
    }

    // MARK: Serialization

    public func xml(padding: Bool = true) -> String {
        var prefixes: [String: String] = [NS.rdf: "rdf", NS.xml: "xml"]
        var used: Set<String> = ["rdf", "xml", "x"]
        func collect(_ n: XMPNode) {
            if prefixes[n.ns] == nil {
                var p = XMPSchema.prefix(for: n.ns) ?? (n.prefix.isEmpty ? "ns1" : n.prefix)
                var i = 1
                while used.contains(p) {
                    i += 1
                    p = "ns\(i)"
                }
                prefixes[n.ns] = p
                used.insert(p)
            }
            n.qualifiers.forEach(collect)
            n.children?.forEach(collect)
        }
        nodes.forEach(collect)
        var s = "<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n"
        s += "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"" + (toolkit.map { " x:xmptk=\"\(Self.esc($0, attr: true))\"" } ?? "") + ">\n"
        s += " <rdf:RDF xmlns:rdf=\"\(NS.rdf)\">\n  <rdf:Description rdf:about=\"\(Self.esc(about, attr: true))\""
        for (ns, p) in prefixes.sorted(by: { $0.value < $1.value }) where p != "rdf" && p != "xml" && !ns.isEmpty {
            s += "\n    xmlns:\(p)=\"\(Self.esc(ns, attr: true))\""
        }
        s += ">\n"
        func write(_ n: XMPNode, _ depth: Int) {
            let pad = String(repeating: " ", count: depth)
            let p = prefixes[n.ns] ?? ""
            let tag = p.isEmpty ? n.name : "\(p):\(n.name)"
            let lang = n.lang.map { " xml:lang=\"\(Self.esc($0, attr: true))\"" } ?? ""
            if !n.qualifiers.isEmpty {
                s += "\(pad)<\(tag)\(lang) rdf:parseType=\"Resource\">\n"
                var v = n
                v.qualifiers = []
                v.lang = nil
                v.ns = NS.rdf
                v.name = "value"
                write(v, depth + 1)
                n.qualifiers.forEach { write($0, depth + 1) }
                s += "\(pad)</\(tag)>\n"
                return
            }
            switch n.value {
            case .simple(let t): s += t.isEmpty ? "\(pad)<\(tag)\(lang)/>\n" : "\(pad)<\(tag)\(lang)>\(Self.esc(t))</\(tag)>\n"
            case .uri(let u): s += "\(pad)<\(tag)\(lang) rdf:resource=\"\(Self.esc(u, attr: true))\"/>\n"
            case .structure(let f):
                s += "\(pad)<\(tag)\(lang) rdf:parseType=\"Resource\">\n"
                f.forEach { write($0, depth + 1) }
                s += "\(pad)</\(tag)>\n"
            case .array(let k, let items):
                s += "\(pad)<\(tag)\(lang)>\n\(pad) <rdf:\(k.rawValue)>\n"
                items.forEach { write($0, depth + 2) }
                s += "\(pad) </rdf:\(k.rawValue)>\n\(pad)</\(tag)>\n"
            }
        }
        nodes.forEach { write($0, 3) }
        s += "  </rdf:Description>\n </rdf:RDF>\n</x:xmpmeta>\n"
        if padding { s += String(repeating: String(repeating: " ", count: 99) + "\n", count: 20) }
        return s + "<?xpacket end=\"w\"?>"
    }

    private static func esc(_ s: String, attr: Bool = false) -> String {
        var o = ""
        for u in s.unicodeScalars {
            switch u {
            case "&": o += "&amp;"
            case "<": o += "&lt;"
            case ">": o += "&gt;"
            case "\"" where attr: o += "&quot;"
            case "\r": o += "&#xD;"
            case "\n" where attr, "\t" where attr: o += "&#\(u.value);"
            case _ where u.value < 0x20 && u != "\n" && u != "\t": break  // not allowed in XML 1.0
            default: o.unicodeScalars.append(u)
            }
        }
        return o
    }
}

// MARK: - Known schemas

public enum XMPSchema {
    public enum ValueType: Sendable { case text, date, bool, integer, uri, langAlt, bag, seq, choice([String]) }
    public struct Property: Identifiable, Sendable {
        public var ns: String, prefix: String, name: String, label: String, type: ValueType
        public var id: String { ns + name }
    }
    public struct Schema: Identifiable, Sendable {
        public var ns: String, prefix: String, title: String, properties: [Property]
        public var id: String { ns }
    }

    private static func s(_ ns: String, _ p: String, _ title: String, _ props: [(String, String, ValueType)]) -> Schema {
        Schema(
            ns: ns, prefix: p, title: title,
            properties: props.map { Property(ns: ns, prefix: p, name: $0.0, label: $0.1, type: $0.2) })
    }

    public static let all: [Schema] = [
        s(
            NS.dc, "dc", "Dublin Core",
            [
                ("title", L("Title"), .langAlt), ("creator", L("Authors"), .seq), ("description", L("Description"), .langAlt),
                ("subject", L("Keywords"), .bag), ("publisher", L("Publishers"), .bag), ("contributor", L("Contributors"), .bag),
                ("date", L("Dates"), .seq), ("type", L("Type"), .bag), ("format", L("Format"), .text),
                ("identifier", L("Identifier"), .text),
                ("source", L("Source"), .text), ("language", L("Languages"), .bag), ("relation", L("Relations"), .bag),
                ("coverage", L("Coverage"), .text),
                ("rights", L("Rights"), .langAlt),
            ]),
        s(
            NS.xmp, "xmp", "XMP Base",
            [
                ("CreateDate", L("Creation date"), .date), ("ModifyDate", L("Modification date"), .date),
                ("MetadataDate", L("Metadata date"), .date),
                ("CreatorTool", L("Application"), .text), ("Label", L("Label"), .text), ("Nickname", L("Nickname"), .text),
                ("Rating", L("Rating"), .integer), ("BaseURL", L("Base URL"), .uri), ("Identifier", L("Identifiers"), .bag),
            ]),
        s(
            NS.pdf, "pdf", "Adobe PDF",
            [
                ("Producer", L("PDF producer"), .text), ("Keywords", L("Keywords"), .text),
                ("PDFVersion", L("PDF version"), .text),
                ("Trapped", "Trapping", .choice(["True", "False", "Unknown"])),
            ]),
        s(
            NS.xmpRights, "xmpRights", L("Rights"),
            [
                ("Marked", L("Copyrighted"), .bool), ("Owner", L("Owners"), .bag), ("UsageTerms", L("Usage terms"), .langAlt),
                ("WebStatement", L("Rights web page"), .uri), ("Certificate", L("Certificate"), .uri),
            ]),
        s(
            NS.xmpMM, "xmpMM", L("Media Management"),
            [
                ("DocumentID", L("Document ID"), .text), ("InstanceID", L("Instance ID"), .text),
                ("OriginalDocumentID", L("Original document ID"), .text),
                ("RenditionClass", L("Rendition class"), .text), ("VersionID", L("Version ID"), .text),
                ("History", L("History"), .seq),
                ("DerivedFrom", L("Derived from"), .text),
            ]),
        s(
            NS.pdfaid, "pdfaid", L("PDF/A Conformance"),
            [
                ("part", L("Part"), .integer), ("conformance", L("Level"), .choice(["A", "B", "U", "E", "F"])),
                ("rev", L("Revision"), .integer),
                ("amd", L("Amendment"), .text),
            ]),
        s(NS.pdfuaid, "pdfuaid", L("PDF/UA Conformance"), [("part", L("Part"), .integer), ("rev", L("Revision"), .integer)]),
        s(NS.pdfxid, "pdfxid", L("PDF/X Conformance"), [("GTS_PDFXVersion", L("PDF/X version"), .text)]),
        s(
            NS.photoshop, "photoshop", "Photoshop",
            [
                ("AuthorsPosition", L("Author’s position"), .text), ("CaptionWriter", L("Caption writer"), .text),
                ("Headline", L("Headline"), .text), ("Credit", L("Credit"), .text), ("Source", L("Source"), .text),
                ("City", L("City"), .text), ("Country", L("Country"), .text), ("DateCreated", L("Creation date"), .date),
                ("Instructions", L("Instructions"), .text), ("Category", L("Category"), .text),
            ]),
        s(
            NS.prism, "prism", "PRISM",
            [
                ("publicationName", L("Publication"), .text), ("doi", "DOI", .text), ("issn", "ISSN", .text),
                ("isbn", "ISBN", .text),
                ("volume", "Volume", .text), ("number", L("Number"), .text), ("startingPage", L("First page shown"), .text),
                ("endingPage", L("Ending page"), .text), ("coverDate", L("Cover date"), .date), ("url", "URL", .uri),
            ]),
        s(
            NS.cc, "cc", "Creative Commons",
            [
                ("license", L("License"), .uri), ("attributionName", L("Attribution"), .text),
                ("attributionURL", L("Attribution URL"), .uri),
            ]),
        s(NS.pdfx, "pdfx", L("Custom Properties"), []),
    ]

    private static let byID = Dictionary(all.flatMap(\.properties).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    private static let prefixes = Dictionary(uniqueKeysWithValues: all.map { ($0.ns, $0.prefix) })

    public static func property(_ ns: String, _ name: String) -> Property? { byID[ns + name] }
    public static func prefix(for ns: String) -> String? { prefixes[ns] }
    public static func title(for ns: String) -> String? { all.first { $0.ns == ns }?.title }

    /// Recognizes dates outside the known schemas too.
    public static func isDate(_ n: XMPNode) -> Bool {
        if case .date? = property(n.ns, n.name)?.type { return true }
        guard let t = n.text, t.count >= 10, t.count < 40 else { return false }
        let hint = n.name.lowercased()
        return (hint.hasSuffix("date") || hint == "when" || hint.contains("modified") || hint.contains("created"))
            && PDFDate(t) != nil
    }
}
