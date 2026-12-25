import Foundation

/// Low-level PDF reader with lazy object loading and recovery of damaged files.
public final class PDFFile: @unchecked Sendable {
    enum Entry: Equatable {
        case free
        case offset(Int, gen: Int)
        case compressed(stream: Int, index: Int)
    }

    struct Section {
        var offset: Int
        var isStream: Bool
        var entries: [Int: Entry]
        var trailer: PDFDict
        var end: Int
    }

    let buf: ByteBuffer
    /// Difference between declared offsets and real positions (stray bytes before `%PDF`).
    let base: Int
    public let headerVersion: String
    /// Xref sections from newest to oldest, with linearized pairs already merged.
    private(set) var sections: [Section] = []
    private(set) var entries: [Int: Entry] = [:]
    public private(set) var trailer = PDFDict()
    public private(set) var isLinearized = false
    public private(set) var wasRepaired = false
    private(set) var security: SecurityHandler?

    private var cache: [Int: PDFObject] = [:]
    private var objStreams: [Int: [Int: PDFObject]] = [:]
    private var loading: Set<Int> = []
    private let lock = NSRecursiveLock()

    public var data: Data { buf.data }
    public var isEncrypted: Bool { trailer["Encrypt"] != nil }
    public var usesXRefStreams: Bool { sections.first?.isStream ?? false }
    public var maxObjectNumber: Int { max(entries.keys.max() ?? 0, (trailer["Size"]?.intValue ?? 1) - 1) }
    public var objectNumbers: [Int] { entries.filter { $0.value != .free }.keys.sorted() }

    public static func isPDF(_ d: Data) -> Bool { d.prefix(1024).range(of: Data("%PDF-".utf8)) != nil }

    public init(data: Data, password: String = "") throws {
        buf = ByteBuffer(data)
        guard let h = buf.find("%PDF-", from: 0, to: min(buf.count, 1 << 16)) else { throw PDFError.notPDF }
        var v = ""
        var i = h + 5
        while i < buf.count, v.count < 4, !isPDFSpace(buf.p[i]) {
            v.unicodeScalars.append(Unicode.Scalar(buf.p[i]))
            i += 1
        }
        headerVersion = v.isEmpty ? "1.4" : v

        var start: Int?
        if let s = buf.findLast("startxref", before: buf.count) {
            var lx = Lexer(buf, at: s + 9)
            start = lx.uint()
        }
        var b = 0
        if h > 0, let s = start, !Self.looksLikeXRef(buf, s), Self.looksLikeXRef(buf, s + h) { b = h }
        base = b

        do {
            guard let start, start > 0 || !sections.isEmpty else { throw PDFError.damaged(L("missing startxref")) }
            try loadChain(from: start + base)
            guard trailer["Root"]?.refValue != nil else { throw PDFError.damaged(L("missing catalog")) }
        } catch { try repair() }

        try openSecurity(password)
        if catalog["Pages"] == nil, !wasRepaired {
            try repair()
            try openSecurity(password)
        }
        isLinearized = isLinearized || detectLinearized()
    }

    private static func looksLikeXRef(_ b: ByteBuffer, _ at: Int) -> Bool {
        guard at > 0, at < b.count else { return false }
        var lx = Lexer(b, at: at)
        if lx.accept("xref") { return true }
        return lx.uint() != nil && lx.uint() != nil && lx.accept("obj")
    }

    private func openSecurity(_ password: String) throws {
        security = nil
        guard let e = resolve(trailer["Encrypt"])?.dictValue else { return }
        // Dictionary values can be indirect
        let full = PDFDict(e.pairs.map { ($0.key, resolve($0.value) ?? .null) })
        let id0 = resolve(trailer["ID"])?.arrayValue?.first?.stringData ?? Data()
        let h = try SecurityHandler.open(dict: full, id0: id0, password: password)
        lock.lock()
        cache.removeAll()
        objStreams.removeAll()
        lock.unlock()
        security = h
    }

    private func detectLinearized() -> Bool {
        var lx = Lexer(buf, at: base)
        guard lx.uint() != nil, lx.uint() != nil, lx.accept("obj"), let d = try? lx.object().dictValue else { return false }
        return d["Linearized"] != nil && (d["L"]?.intValue == buf.count)
    }

    // MARK: - Xref tables

    private func loadChain(from start: Int) throws {
        var list: [Section] = []
        var seen = Set<Int>()
        var next: Int? = start
        while let off = next, !seen.contains(off), list.count < 4096 {
            seen.insert(off)
            var s: Section
            do { s = try readSection(at: off) } catch { if list.isEmpty { throw error } else { break } }
            if !s.isStream, let x = s.trailer["XRefStm"]?.intValue, let h = try? readSection(at: x + base) {
                s.entries.merge(h.entries) { a, b in a == .free ? b : a }
            }
            next = s.trailer["Prev"]?.intValue.map { $0 + base }
            list.append(s)
        }
        // Linearized pair: the first page section physically precedes the main one
        var out: [Section] = []
        for s in list {
            if var l = out.last, let p = l.trailer["Prev"]?.intValue, p + base == s.offset, s.offset > l.offset {
                l.entries.merge(s.entries) { a, _ in a }
                l.end = max(l.end, s.end)
                l.trailer["Prev"] = s.trailer["Prev"]
                out[out.count - 1] = l
                isLinearized = true
            } else {
                out.append(s)
            }
        }
        sections = out
        entries = [:]
        for s in out { entries.merge(s.entries) { a, _ in a } }
        trailer = out.first?.trailer ?? PDFDict()
        if trailer["Root"] == nil { trailer["Root"] = out.lazy.compactMap { $0.trailer["Root"] }.first }
    }

    private func endOfRevision(after off: Int) -> Int {
        guard let s = buf.find("startxref", from: off), let e = buf.find("%%EOF", from: s) else { return buf.count }
        var i = e + 5
        if buf.at(i) == 13 { i += 1 }
        if i < buf.count, buf.at(i) == 10 { i += 1 }
        return min(i, buf.count)
    }

    private func readSection(at off: Int) throws -> Section {
        guard off >= 0, off < buf.count else { throw PDFError.damaged(L("xref offset outside the file")) }
        var lx = Lexer(buf, at: off)
        if lx.accept("xref") {
            var ents: [Int: Entry] = [:]
            while !lx.accept("trailer") {
                guard var first = lx.uint(), let n = lx.uint() else { throw PDFError.damaged(L("unreadable xref table")) }
                for i in 0..<n {
                    lx.skipSpace()
                    if buf.at(lx.pos) == 0x74 { break }
                    guard let o = lx.uint(), let g = lx.uint() else { throw PDFError.damaged(L("unreadable xref entry")) }
                    lx.skipSpace()
                    let t = buf.at(lx.pos)
                    lx.pos += 1
                    // Some producers number from 1 a table that really starts at free entry 0
                    if i == 0, first == 1, t == 0x66, g == 65535, o == 0 { first = 0 }
                    ents[first + i] = t == 0x6E && o > 0 ? .offset(o + base, gen: g) : .free
                }
            }
            guard let t = try lx.object().dictValue else { throw PDFError.damaged(L("unreadable trailer")) }
            return Section(offset: off, isStream: false, entries: ents, trailer: t, end: endOfRevision(after: lx.pos))
        }
        guard lx.uint() != nil, lx.uint() != nil, lx.accept("obj") else { throw PDFError.damaged(L("missing xref")) }
        let o = try body(&lx, ref: nil)
        guard let s = o.streamValue, s.dict["Type"]?.nameValue == "XRef",
            let d = Filters.decode(s, resolve: { $0 })
        else { throw PDFError.damaged(L("unreadable xref stream")) }
        let w = (s.dict["W"]?.arrayValue ?? []).map { $0.intValue ?? 0 }
        guard w.count >= 3, w.allSatisfy({ $0 >= 0 && $0 <= 8 }), w[0] + w[1] + w[2] > 0 else {
            throw PDFError.damaged(L("unreadable xref stream"))
        }
        let index = s.dict["Index"]?.arrayValue?.map { $0.intValue ?? 0 } ?? [0, s.dict["Size"]?.intValue ?? 0]
        let b = [UInt8](d)
        let row = w[0] + w[1] + w[2]
        var ents: [Int: Entry] = [:]
        var pos = 0
        func field(_ n: Int, _ def: Int) -> Int {
            if n == 0 { return def }
            var v = 0
            for _ in 0..<n {
                v = (v & 0xFFFF_FFFF_FFFF) << 8 | Int(b[pos])
                pos += 1
            }
            return v
        }
        outer: for k in stride(from: 0, to: index.count - 1, by: 2) {
            for i in 0..<max(0, index[k + 1]) {
                guard pos + row <= b.count else { break outer }
                let t = field(w[0], 1)
                let x = field(w[1], 0)
                let y = field(w[2], 0)
                switch t {
                case 1: ents[index[k] + i] = .offset(x + base, gen: y)
                case 2: ents[index[k] + i] = .compressed(stream: x, index: y)
                default: ents[index[k] + i] = .free
                }
            }
        }
        return Section(offset: off, isStream: true, entries: ents, trailer: s.dict, end: endOfRevision(after: off))
    }

    /// Rebuilds the table by scanning the whole file.
    private func repair() throws {
        wasRepaired = true
        lock.lock()
        cache.removeAll()
        objStreams.removeAll()
        lock.unlock()
        security = nil
        var ents: [Int: Entry] = [:]
        var tr = PDFDict()
        var xrefTr = PDFDict()
        var objStms: [Int] = []
        var catalogRef: ObjRef?
        var i = 0
        while let k = buf.find("obj", from: i) {
            i = k + 3
            guard k > 3, buf.at(k - 1) != 0x64 /* endobj */ else { continue }
            var j = k - 1
            while j > 0, isPDFSpace(buf.p[j]) { j -= 1 }
            var e = j
            while j >= 0, buf.p[j] >= 0x30, buf.p[j] <= 0x39 { j -= 1 }
            guard e > j, j > 0, isPDFSpace(buf.p[j]) else { continue }
            let gen = Int(String(decoding: buf.slice(j + 1, e + 1), as: UTF8.self)) ?? 0
            while j > 0, isPDFSpace(buf.p[j]) { j -= 1 }
            e = j
            while j >= 0, buf.p[j] >= 0x30, buf.p[j] <= 0x39 { j -= 1 }
            guard e > j, let num = Int(String(decoding: buf.slice(j + 1, e + 1), as: UTF8.self)), num > 0, num < 1 << 28 else {
                continue
            }
            ents[num] = .offset(j + 1, gen: gen)
            var lx = Lexer(buf, at: i)
            lx.skipSpace()
            guard buf.at(lx.pos) == 0x3C, buf.at(lx.pos + 1) == 0x3C, let d = try? lx.object().dictValue else { continue }
            switch d["Type"]?.nameValue {
            case "ObjStm": objStms.append(num)
            case "Catalog": catalogRef = ObjRef(num, gen)
            case "XRef": for (k, v) in d.pairs where ["Root", "Info", "ID", "Encrypt"].contains(k) { xrefTr[k] = v }
            default: break
            }
        }
        i = 0
        while let k = buf.find("trailer", from: i) {
            i = k + 7
            var lx = Lexer(buf, at: i)
            if let d = try? lx.object().dictValue { for (k, v) in d.pairs { tr[k] = v } }
        }
        for (k, v) in xrefTr.pairs where tr[k] == nil { tr[k] = v }
        entries = ents
        trailer = tr
        if tr["Encrypt"] != nil { try? openSecurity("") }
        for n in objStms {
            guard let s = object(n)?.streamValue, let list = parseObjStm(s) else { continue }
            for (idx, m) in list.keys.sorted().enumerated() {
                if entries[m] == nil { entries[m] = .compressed(stream: n, index: idx) }
                if list[m]?.dictValue?["Type"]?.nameValue == "Catalog" { catalogRef = catalogRef ?? ObjRef(m) }
            }
        }
        if resolve(trailer["Root"])?.dictValue?["Pages"] == nil {
            guard let catalogRef else { throw PDFError.damaged(L("the document catalog could not be found")) }
            trailer["Root"] = .ref(catalogRef)
        }
        trailer["Prev"] = nil
        trailer["XRefStm"] = nil
        trailer["Size"] = .int((entries.keys.max() ?? 0) + 1)
        sections = [Section(offset: 0, isStream: !objStms.isEmpty, entries: entries, trailer: trailer, end: buf.count)]
    }

    // MARK: - Objects

    private func body(_ lx: inout Lexer, ref: ObjRef?) throws -> PDFObject {
        let o = try lx.object()
        guard case .dict(var d) = o, lx.accept("stream") else { return o }
        var p = lx.pos
        if buf.at(p) == 13 { p += 1 }
        if buf.at(p) == 10 { p += 1 }
        var end: Int?
        if let n = resolve(d["Length"])?.intValue, n >= 0, p + n <= buf.count {
            var t = Lexer(buf, at: p + n)
            if t.accept("endstream") || t.accept("endobj") { end = p + n }
        }
        if end == nil {
            var e = buf.find("endstream", from: p) ?? buf.find("endobj", from: p) ?? buf.count
            if e > p, buf.at(e - 1) == 10 { e -= 1 }
            if e > p, buf.at(e - 1) == 13 { e -= 1 }
            end = e
            d["Length"] = .int(e - p)
        }
        lx.pos = end!
        return .stream(PDFStream(dict: d, raw: buf.slice(p, end!)))
    }

    private func parseObjStm(_ s: PDFStream) -> [Int: PDFObject]? {
        guard let d = Filters.decode(s, resolve: resolve), let n = resolve(s.dict["N"])?.intValue,
            let first = resolve(s.dict["First"])?.intValue
        else { return nil }
        let b = ByteBuffer(d)
        var head = Lexer(b)
        var out: [Int: PDFObject] = [:]
        for _ in 0..<n {
            guard let num = head.uint(), let off = head.uint() else { break }
            var lx = Lexer(b, at: first + off)
            if let o = try? lx.object() { out[num] = o }
        }
        return out
    }

    public func object(_ num: Int) -> PDFObject? {
        lock.lock()
        defer { lock.unlock() }
        if let c = cache[num] { return c }
        guard let e = entries[num], !loading.contains(num) else { return nil }
        loading.insert(num)
        defer { loading.remove(num) }
        var result: PDFObject?
        switch e {
        case .free: return nil
        case .offset(let off, _):
            var lx = Lexer(buf, at: off)
            guard let n = lx.uint(), let g = lx.uint(), lx.accept("obj"), n == num else {
                if !wasRepaired, trailer["Root"] != nil {
                    try? repairKeepingSecurity()
                    return object(num)
                }
                return nil
            }
            let ref = ObjRef(n, g)
            guard let o = try? body(&lx, ref: ref) else { return nil }
            let isEncryptDict = trailer["Encrypt"]?.refValue?.num == num
            result = isEncryptDict ? o : security?.decrypt(o, ref: ref) ?? o
        case .compressed(let stm, _):
            if objStreams[stm] == nil {
                guard stm != num, let s = object(stm)?.streamValue else { return nil }
                objStreams[stm] = parseObjStm(s) ?? [:]
            }
            result = objStreams[stm]?[num]
        }
        if let result { cache[num] = result }
        return result
    }

    private func repairKeepingSecurity() throws {
        let s = security
        try repair()
        if s != nil {
            security = s
            cache.removeAll()
            objStreams.removeAll()
        }
        loading.removeAll()
    }

    public func generation(_ num: Int) -> Int { if case .offset(_, let g)? = entries[num] { g } else { 0 } }

    public func resolve(_ o: PDFObject?) -> PDFObject? {
        var cur = o
        var n = 0
        while case .ref(let r)? = cur, n < 32 {
            cur = object(r.num)
            n += 1
        }
        if case .null? = cur { return nil }
        return cur
    }

    public func decoded(_ s: PDFStream) -> Data? { Filters.decode(s, resolve: resolve) }

    public var catalog: PDFDict { resolve(trailer["Root"])?.dictValue ?? PDFDict() }
    public var info: PDFDict { resolve(trailer["Info"])?.dictValue ?? PDFDict() }

    /// Effective version. The catalog wins when it is higher.
    public var version: String {
        let c = resolve(catalog["Version"])?.nameValue ?? ""
        return c.compare(headerVersion, options: .numeric) == .orderedDescending ? c : headerVersion
    }

    // MARK: - Pages

    public struct Page: Sendable {
        public var ref: ObjRef
        public var dict: PDFDict
    }

    /// All pages, with inherited attributes already applied.
    public lazy var pages: [Page] = {
        lock.lock()
        defer { lock.unlock() }
        var out: [Page] = []
        var seen = Set<Int>()
        let inherit = ["MediaBox", "CropBox", "Rotate", "Resources"]
        func walk(_ o: PDFObject?, _ inherited: PDFDict) {
            guard let r = o?.refValue, seen.insert(r.num).inserted, let d = resolve(o)?.dictValue else { return }
            var inh = inherited
            for k in inherit { if let v = d[k] { inh[k] = v } }
            if let kids = resolve(d["Kids"])?.arrayValue {
                kids.forEach { walk($0, inh) }
            } else {
                var p = d
                for (k, v) in inh.pairs where p[k] == nil { p[k] = v }
                out.append(Page(ref: r, dict: p))
            }
        }
        walk(catalog["Pages"], PDFDict())
        return out
    }()

    lazy var signatureFieldsCache: [SignatureField] = Signatures.fields(self).filter { $0.type == "Sig" }

    /// Computes lazy properties up front. Call it off the main thread.
    public func warmUp() {
        lock.lock()
        _ = pages
        _ = revisions
        _ = signatureFieldsCache
        lock.unlock()
    }

    // MARK: - Name and number trees

    public func nameTree(_ root: PDFObject?) -> [(key: Data, value: PDFObject)] {
        var out: [(Data, PDFObject)] = []
        var seen = Set<Int>()
        func walk(_ o: PDFObject?) {
            if let r = o?.refValue, !seen.insert(r.num).inserted { return }
            guard let d = resolve(o)?.dictValue else { return }
            if let a = resolve(d["Names"])?.arrayValue {
                for i in stride(from: 0, to: a.count - 1, by: 2) {
                    if let k = resolve(a[i])?.stringData { out.append((k, a[i + 1])) }
                }
            }
            resolve(d["Kids"])?.arrayValue?.forEach(walk)
        }
        walk(root)
        return out
    }

    public func numberTree(_ root: PDFObject?) -> [(key: Int, value: PDFObject)] {
        var out: [(Int, PDFObject)] = []
        var seen = Set<Int>()
        func walk(_ o: PDFObject?) {
            if let r = o?.refValue, !seen.insert(r.num).inserted { return }
            guard let d = resolve(o)?.dictValue else { return }
            if let a = resolve(d["Nums"])?.arrayValue {
                for i in stride(from: 0, to: a.count - 1, by: 2) {
                    if let k = resolve(a[i])?.intValue { out.append((k, a[i + 1])) }
                }
            }
            resolve(d["Kids"])?.arrayValue?.forEach(walk)
        }
        walk(root)
        return out.sorted { $0.0 < $1.0 }
    }

    // MARK: - Revisions

    public struct Revision: Identifiable, Sendable, Hashable {
        /// 1 is the original version.
        public var number: Int
        public var end: Int
        public var start: Int
        public var changedObjects: [Int]
        public var id: Int { number }
        public var size: Int { end - start }
    }

    public lazy var revisions: [Revision] = {
        var out: [Revision] = []
        var prev = 0
        for (i, s) in sections.reversed().enumerated() {
            let end = i == sections.count - 1 ? buf.count : s.end
            out.append(
                Revision(
                    number: i + 1, end: end, start: prev,
                    changedObjects: s.entries.filter { $0.value != .free }.keys.sorted()))
            prev = end
        }
        return out
    }()

    /// File contents as they were at the end of the given revision.
    public func data(ofRevision n: Int) -> Data? {
        revisions.first { $0.number == n }.map { buf.slice(0, $0.end) }
    }
}
