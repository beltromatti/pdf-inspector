import Foundation

public struct FontInfo: Identifiable, Hashable, Sendable {
    public var name: String, type: String, embedded: Bool, subset: Bool
    public var id: String { name + type }
}

/// Result of a full object scan, which runs in the background.
public struct ScanReport: Sendable {
    public var objectCount = 0
    public var streamBytes = 0
    public var fonts: [FontInfo] = []
    public var images = 0
    public var formFields = 0
    public var annotations: [String: Int] = [:]
    public var commentAuthors: Set<String> = []
    public var links = 0
    public var layers: [String] = []
    public var outputIntents: [String] = []
    public var hasXFA = false
    public var launchActions = 0
    public var annotationAttachments: [Attachment] = []
    public var isTagged = false
    public var outlineItems = 0
    public var cleanup: [CleanupItem: Int] = [:]
}

public enum DocumentScanner {
    public static func scan(_ f: PDFFile) -> ScanReport {
        var r = ScanReport()
        var fonts = Set<FontInfo>()
        func bump(_ c: CleanupItem) { r.cleanup[c, default: 0] += 1 }
        let cat = f.catalog
        let metaRef = cat["Metadata"]?.refValue?.num

        func inspect(_ d: PDFDict, depth: Int = 0) {
            switch d["S"]?.nameValue {
            case "JavaScript": bump(.javascript)
            case "URI" where d["URI"] != nil: r.links += 1
            case "Launch": r.launchActions += 1
            default: break
            }
            guard depth < 6 else { return }
            for (_, v) in d.pairs {
                if case .dict(let c) = v {
                    inspect(c, depth: depth + 1)
                } else if case .array(let a) = v {
                    for case .dict(let c) in a { inspect(c, depth: depth + 1) }
                }
            }
        }

        for n in f.objectNumbers {
            if Task.isCancelled { return r }
            guard let o = f.object(n), let d = o.dictValue else { continue }
            r.objectCount += 1
            inspect(d)
            if d["PieceInfo"] != nil { bump(.pieceInfo) }
            if d["Metadata"] != nil, d["Type"]?.nameValue != "Catalog", d["Metadata"]?.refValue?.num != metaRef {
                bump(.objectMetadata)
            }
            if case .stream(let s) = o {
                r.streamBytes += s.raw.count
                if d["Subtype"]?.nameValue == "Image" {
                    r.images += 1
                    if Filters.names(d, resolve: f.resolve) == ["DCTDecode"], JPEGCleaner.hasMetadata(s.raw) { bump(.imageExif) }
                }
            }
            if d["Type"]?.nameValue == "Font", let sub = d["Subtype"]?.nameValue, !sub.hasPrefix("CIDFont") {
                let raw = f.resolve(d["BaseFont"])?.nameValue ?? f.resolve(d["Name"])?.nameValue ?? L("Untitled")
                let desc = f.resolve(d["DescendantFonts"])?.arrayValue?.first.flatMap { f.resolve($0)?.dictValue } ?? d
                let fd = f.resolve(desc["FontDescriptor"])?.dictValue
                let subset = raw.count > 7 && raw.dropFirst(6).first == "+" && raw.prefix(6).allSatisfy(\.isUppercase)
                let kind = f.resolve(desc["Subtype"])?.nameValue ?? sub
                fonts.insert(
                    FontInfo(
                        name: subset ? String(raw.dropFirst(7)) : raw,
                        type: [
                            "CIDFontType0": "CID (CFF)", "CIDFontType2": "CID TrueType", "Type1": "Type 1", "Type3": "Type 3",
                        ][kind] ?? kind,
                        embedded: sub == "Type3" || fd?["FontFile"] != nil || fd?["FontFile2"] != nil || fd?["FontFile3"] != nil,
                        subset: subset))
            }
        }
        r.fonts = fonts.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        for (i, p) in f.pages.enumerated() {
            if Task.isCancelled { return r }
            if p.dict["Thumb"] != nil { bump(.thumbnails) }
            for a in f.resolve(p.dict["Annots"])?.arrayValue ?? [] {
                guard let d = f.resolve(a)?.dictValue, let st = f.resolve(d["Subtype"])?.nameValue else { continue }
                r.annotations[st, default: 0] += 1
                if st == "Widget" || st == "Link" { continue }
                if let t = f.resolve(d["T"])?.textValue, !t.isEmpty {
                    r.commentAuthors.insert(t)
                    bump(.annotationAuthors)
                }
                if st == "FileAttachment", let fs = d["FS"],
                    let at = Attachment(file: f, key: nil, spec: fs, page: i, annotation: a.refValue?.num)
                {
                    r.annotationAttachments.append(at)
                }
            }
        }
        let names = f.resolve(cat["Names"])?.dictValue
        let emb = f.nameTree(names?["EmbeddedFiles"]).count + r.annotationAttachments.count
        if emb > 0 { r.cleanup[.attachments] = emb }
        if cat["SpiderInfo"] != nil || names?["URLS"] != nil || names?["IDS"] != nil { bump(.webCapture) }
        r.layers =
            f.resolve(f.resolve(cat["OCProperties"])?.dictValue?["OCGs"])?.arrayValue?
            .compactMap { f.resolve(f.resolve($0)?.dictValue?["Name"])?.textValue } ?? []
        r.outputIntents =
            f.resolve(cat["OutputIntents"])?.arrayValue?.compactMap {
                let d = f.resolve($0)?.dictValue
                return f.resolve(d?["OutputConditionIdentifier"])?.textValue ?? f.resolve(d?["Info"])?.textValue
                    ?? f.resolve(d?["S"])?.nameValue
            } ?? []
        if let af = f.resolve(cat["AcroForm"])?.dictValue {
            r.hasXFA = af["XFA"] != nil
            r.formFields = Signatures.fields(f).count
        }
        r.isTagged = cat["StructTreeRoot"] != nil
        r.outlineItems = countOutline(f, f.resolve(cat["Outlines"])?.dictValue)
        return r
    }

    private static func countOutline(_ f: PDFFile, _ root: PDFDict?) -> Int {
        var n = 0
        var seen = Set<Int>()
        var stack = [root?["First"]?.refValue]
        while let r = stack.popLast() {
            guard let r, seen.insert(r.num).inserted, let d = f.object(r.num)?.dictValue, n < 100_000 else { continue }
            n += 1
            stack.append(d["Next"]?.refValue)
            stack.append(d["First"]?.refValue)
        }
        return n
    }
}

/// Strips informational segments from JPEGs without recompressing them.
enum JPEGCleaner {
    private static func segments(_ b: [UInt8]) -> [(range: Range<Int>, meta: Bool)]? {
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
        var out: [(Range<Int>, Bool)] = [(0..<2, false)]
        var i = 2
        while i + 4 <= b.count, b[i] == 0xFF {
            let m = b[i + 1]
            if m == 0xFF {
                i += 1
                continue
            }
            if m == 0xDA { break }
            let len = Int(b[i + 2]) << 8 | Int(b[i + 3])
            let end = i + 2 + len
            guard len >= 2, end <= b.count else { return nil }
            let icc = m == 0xE2 && Array(b[(i + 4)..<min(end, i + 15)]) == Array("ICC_PROFILE".utf8)
            // APP0 and APP14 (Adobe) affect color, so they stay
            let meta = (m >= 0xE1 && m <= 0xEF && m != 0xEE && !icc) || m == 0xFE
            out.append((i..<end, meta))
            i = end
        }
        out.append((i..<b.count, false))
        return out
    }
    static func hasMetadata(_ d: Data) -> Bool { segments([UInt8](d.prefix(1 << 18)))?.contains { $0.meta } ?? false }
    static func clean(_ d: Data) -> Data {
        let b = [UInt8](d)
        guard let s = segments(b), s.contains(where: \.meta) else { return d }
        var out = Data()
        for x in s where !x.meta { out.append(contentsOf: b[x.range]) }
        return out
    }
}

enum Cleaner {
    static func apply(_ items: Set<CleanupItem>, to ed: PDFEditor) {
        guard !items.isEmpty else { return }
        let f = ed.base
        var cat = ed.catalog
        ed.updateDict(in: &cat, key: "Names") { n in
            if items.contains(.javascript) { n["JavaScript"] = nil }
            if items.contains(.attachments) { n["EmbeddedFiles"] = nil }
            if items.contains(.webCapture) {
                n["URLS"] = nil
                n["IDS"] = nil
            }
        }
        if items.contains(.webCapture) { cat["SpiderInfo"] = nil }
        if items.contains(.attachments) { cat["AF"] = nil }
        ed.catalog = cat

        func isScript(_ o: PDFObject) -> Bool { ed.resolve(o)?.dictValue?["S"]?.nameValue == "JavaScript" }
        func strip(_ d: PDFDict) -> PDFDict {
            var out = PDFDict()
            for (k, v) in d.pairs {
                if items.contains(.javascript),
                    [
                        "OpenAction", "A", "Next", "D", "O", "C", "K", "F", "V", "E", "X", "U", "Fo", "Bl", "PO", "PC", "PV",
                        "PI", "WC", "WS", "DS", "WP", "DP",
                    ].contains(k), isScript(v)
                {
                    continue
                }
                if items.contains(.javascript), k == "AA", let aa = ed.resolve(v)?.dictValue,
                    aa.pairs.allSatisfy({ isScript($0.value) })
                {
                    continue
                }
                switch v {
                case .dict(let c): out[k] = .dict(strip(c))
                case .array(let a):
                    out[k] = .array(
                        a.filter { !items.contains(.javascript) || !isScript($0) }.map {
                            if case .dict(let c) = $0 { .dict(strip(c)) } else { $0 }
                        })
                default: out[k] = v
                }
            }
            return out
        }

        let pageNums = Set(f.pages.map(\.ref.num))
        let catNum = ed.catalogRef.num
        var fileAnnots = Set<Int>()
        for n in Set(f.objectNumbers).union(ed.changed.keys) {
            guard let o = ed.object(n), var d = o.dictValue else { continue }
            let before = d
            if items.contains(.javascript) { d = strip(d) }
            if items.contains(.pieceInfo) { d["PieceInfo"] = nil }
            if items.contains(.objectMetadata), n != catNum { d["Metadata"] = nil }
            if items.contains(.thumbnails), pageNums.contains(n) { d["Thumb"] = nil }
            if let st = d["Subtype"]?.nameValue, d["Rect"] != nil, st != "Widget", st != "Link" {
                if items.contains(.annotationAuthors) {
                    d["T"] = nil
                    d["M"] = nil
                    d["CreationDate"] = nil
                }
                if items.contains(.attachments), st == "FileAttachment" { fileAnnots.insert(n) }
            }
            if case .stream(let s) = o {
                var raw = s.raw
                if items.contains(.imageExif), d["Subtype"]?.nameValue == "Image",
                    Filters.names(d, resolve: ed.resolve) == ["DCTDecode"]
                {
                    raw = JPEGCleaner.clean(raw)
                }
                if d != before || raw != s.raw { ed.set(n, .stream(PDFStream(dict: d, raw: raw))) }
            } else if d != before {
                ed.set(n, .dict(d))
            }
        }
        guard !fileAnnots.isEmpty else { return }
        for p in f.pages {
            guard var d = ed.object(p.ref.num)?.dictValue, let a = ed.resolve(d["Annots"])?.arrayValue else { continue }
            let kept = a.filter { !fileAnnots.contains($0.refValue?.num ?? -1) }
            if kept.count != a.count {
                d["Annots"] = .array(kept)
                ed.set(p.ref.num, .dict(d))
            }
        }
    }
}
