import Foundation

/// Edits layered over a `PDFFile`, written either incrementally or as a full rewrite.
public final class PDFEditor {
    public let base: PDFFile
    public private(set) var changed: [Int: PDFObject] = [:]
    public private(set) var freed: Set<Int> = []
    /// Only the meaningful keys (Root, Info, ID).
    public var trailer: PDFDict
    /// Version to write in the header when rewriting.
    public var headerVersion: String
    private var nextNum: Int

    public init(_ base: PDFFile) {
        self.base = base
        trailer = PDFDict(base.trailer.pairs.filter { ["Root", "Info", "ID"].contains($0.key) }.map { ($0.key, $0.value) })
        headerVersion = base.version
        nextNum = base.maxObjectNumber + 1
    }

    public var hasChanges: Bool {
        !changed.isEmpty || !freed.isEmpty || ["Root", "Info", "ID"].contains { trailer[$0] != base.trailer[$0] }
    }

    public func object(_ num: Int) -> PDFObject? { freed.contains(num) ? nil : changed[num] ?? base.object(num) }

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

    @discardableResult public func add(_ o: PDFObject) -> ObjRef {
        defer { nextNum += 1 }
        changed[nextNum] = o
        return ObjRef(nextNum)
    }

    public func set(_ num: Int, _ o: PDFObject) {
        freed.remove(num)
        if changed[num] == nil, base.object(num) == o { return }
        changed[num] = o
    }

    public func free(_ num: Int) {
        changed[num] = nil
        freed.insert(num)
    }

    public var catalogRef: ObjRef { trailer["Root"]?.refValue ?? ObjRef(0) }
    public var catalog: PDFDict {
        get { resolve(trailer["Root"])?.dictValue ?? PDFDict() }
        set { set(catalogRef.num, .dict(newValue)) }
    }

    /// Edits the dictionary at `container[key]`, whether direct or indirect.
    public func updateDict(in container: inout PDFDict, key: String, _ body: (inout PDFDict) -> Void) {
        if let r = container[key]?.refValue, var d = resolve(container[key])?.dictValue {
            body(&d)
            if case .stream(let s)? = resolve(container[key]) {
                set(r.num, .stream(PDFStream(dict: d, raw: s.raw)))
            } else {
                set(r.num, .dict(d))
            }
        } else {
            var d = container[key]?.dictValue ?? PDFDict()
            body(&d)
            container[key] = d.isEmpty ? nil : .dict(d)
        }
    }

    // MARK: - Writing

    public enum Encryption {
        case keep
        case none
        case set(EncryptionAlgorithm, user: String, owner: String, permissions: PDFPermissions, encryptMetadata: Bool)
    }

    struct Output {
        var data: Data
        var offsets: [Int: Int]
    }

    private static func freshID(_ first: PDFObject?) -> PDFObject {
        let new = PDFObject.string(Cipher.random(16), hex: true)
        return .array([first ?? new, new])
    }

    private func emit(_ o: PDFObject, num: Int, gen: Int, sec: SecurityHandler?, to out: inout Data) {
        let ref = ObjRef(num, gen)
        out.append(contentsOf: "\(num) \(gen) obj\n".utf8)
        let enc: ((Data) -> Data)? = sec.map { s in { s.apply($0, ref: ref, method: s.stringMethod, encrypt: true) } }
        switch o {
        case .stream(var s):
            if let sec, sec.shouldEncryptStream(s.dict) {
                s.raw = sec.apply(s.raw, ref: ref, method: sec.streamMethod, encrypt: true)
            }
            s.dict["Length"] = .int(s.raw.count)
            PDFSyntax.appendDict(s.dict, to: &out, encrypt: enc)
            out.append(contentsOf: "\nstream\n".utf8)
            out.append(s.raw)
            out.append(contentsOf: "\nendstream".utf8)
        case .dict(let d) where d["ByteRange"] != nil:
            // The signature value is never encrypted
            out.append(contentsOf: "<<".utf8)
            for (k, v) in d.pairs {
                PDFSyntax.appendName(k, to: &out)
                out.append(0x20)
                PDFSyntax.append(v, to: &out, encrypt: k == "Contents" ? nil : enc)
            }
            out.append(contentsOf: ">>".utf8)
        default: PDFSyntax.append(o, to: &out, encrypt: enc)
        }
        out.append(contentsOf: "\nendobj\n".utf8)
    }

    /// Appends a revision. Existing bytes, and the signatures covering them, stay intact.
    func incremental() -> Output {
        var out = base.data
        if let l = out.last, l != 10, l != 13 { out.append(10) }
        var offsets: [Int: Int] = [:]
        for num in changed.keys.sorted() {
            offsets[num] = out.count
            emit(changed[num]!, num: num, gen: base.generation(num), sec: base.security, to: &out)
        }
        var tr = trailer
        if tr["ID"] == base.trailer["ID"] { tr["ID"] = Self.freshID(base.resolve(base.trailer["ID"])?.arrayValue?.first) }
        if let e = base.trailer["Encrypt"] { tr["Encrypt"] = e }
        if !base.wasRepaired, let s = base.sections.first { tr["Prev"] = .int(s.offset - base.base) }
        let start = out.count
        var rows: [Int: PDFFile.Entry] = offsets.mapValues { .offset($0 - base.base, gen: 0) }
        for n in offsets.keys { rows[n] = .offset(offsets[n]! - base.base, gen: base.generation(n)) }
        for n in freed where base.entries[n] != nil { rows[n] = .free }
        if base.wasRepaired {
            // The old table is unusable, so write a complete one
            for (n, e) in base.entries where rows[n] == nil {
                if case .offset(let o, let g) = e { rows[n] = .offset(o - base.base, gen: g) } else { rows[n] = e }
            }
        }
        let compressed = rows.values.contains { if case .compressed = $0 { true } else { false } }
        if base.usesXRefStreams || compressed {
            writeXRefStream(rows, trailer: tr, num: nextNum, at: start, relativeTo: base.base, to: &out)
        } else {
            writeXRefTable(rows, trailer: tr, size: nextNum, to: &out)
        }
        out.append(contentsOf: "startxref\n\(start - base.base)\n%%EOF\n".utf8)
        return Output(data: out, offsets: offsets)
    }

    /// Rewrites the whole file, dropping previous revisions and orphaned objects.
    func rewrite(encryption: Encryption = .keep, compress: Bool = true) -> Output {
        // 1. Reachable objects, in visiting order
        var order: [Int] = []
        var seen = Set<Int>()
        var stack: [Int] = []
        func push(_ r: ObjRef) { if seen.insert(r.num).inserted { stack.append(r.num) } }
        trailer["Info"]?.forEachRef(push)
        trailer["Root"]?.forEachRef(push)
        while let n = stack.popLast() {
            guard let o = object(n) else { continue }
            order.append(n)
            var refs: [ObjRef] = []
            o.forEachRef { refs.append($0) }
            refs.reversed().forEach(push)
        }
        var map: [Int: Int] = [:]
        for (i, n) in order.enumerated() { map[n] = i + 1 }
        let remap: (ObjRef) -> PDFObject = { map[$0.num].map { .ref(ObjRef($0)) } ?? .null }

        // 2. Identifier and encryption
        var tr = PDFDict()
        tr["Root"] = trailer["Root"]?.mapRefs(remap)
        if let i = trailer["Info"]?.mapRefs(remap), !i.isNull { tr["Info"] = i }
        let origID = base.resolve(base.trailer["ID"])?.arrayValue?.first
        var id = resolve(trailer["ID"])
        if trailer["ID"] == base.trailer["ID"] || id?.arrayValue?.count != 2 {
            id = Self.freshID(id?.arrayValue?.first ?? origID)
        }
        var sec: SecurityHandler?
        switch encryption {
        case .none: break
        case .keep:
            sec = base.security
            if let s = sec, s.algorithm != .aes256, case .array(var a)? = id, let origID {
                a[0] = origID
                id = .array(a)
            }
        case .set(let alg, let user, let owner, let perms, let em):
            sec = .create(
                algorithm: alg, user: user, owner: owner, permissions: perms, encryptMetadata: em,
                id0: id?.arrayValue?.first?.stringData ?? Data())
        }
        tr["ID"] = id

        // 3. Body
        var ver = headerVersion
        func atLeast(_ v: String) { if ver.compare(v, options: .numeric) == .orderedAscending { ver = v } }
        if let a = sec?.algorithm { atLeast(a == .aes256 ? "1.7" : a == .aes128 ? "1.6" : "1.4") }
        let pack = compress && ver.compare("1.5", options: .numeric) != .orderedAscending
        var out = Data("%PDF-\(ver)\n%".utf8)
        out.append(contentsOf: [0xE2, 0xE3, 0xCF, 0xD3, 0x0A])
        var rows: [Int: PDFFile.Entry] = [:]
        var offsets: [Int: Int] = [:]
        var packed: [(Int, PDFObject)] = []
        for n in order {
            let num = map[n]!
            let o = object(n)!.mapRefs(remap)
            let isSig = o.dictValue?["ByteRange"] != nil
            if pack, !isSig, o.streamValue == nil {
                packed.append((num, o))
                continue
            }
            offsets[num] = out.count
            rows[num] = .offset(out.count, gen: 0)
            emit(o, num: num, gen: 0, sec: sec, to: &out)
        }
        var next = order.count + 1
        for start in stride(from: 0, to: packed.count, by: 200) {
            let group = packed[start..<min(start + 200, packed.count)]
            var head = ""
            var content = Data()
            for (i, (num, o)) in group.enumerated() {
                head += "\(num) \(content.count) "
                PDFSyntax.append(o, to: &content)
                content.append(10)
                rows[num] = .compressed(stream: next, index: i)
            }
            let s = PDFStream(
                dict: [
                    "Type": .name("ObjStm"), "N": .int(group.count), "First": .int(head.utf8.count),
                    "Filter": .name("FlateDecode"),
                ], raw: Zlib.deflate(Data(head.utf8) + content))
            rows[next] = .offset(out.count, gen: 0)
            emit(.stream(s), num: next, gen: 0, sec: sec, to: &out)
            next += 1
        }
        if let sec {
            rows[next] = .offset(out.count, gen: 0)
            emit(.dict(sec.dict), num: next, gen: 0, sec: nil, to: &out)
            tr["Encrypt"] = .ref(ObjRef(next))
            next += 1
        }
        let xref = out.count
        rows[0] = .free
        if pack {
            writeXRefStream(rows, trailer: tr, num: next, at: xref, relativeTo: 0, to: &out)
        } else {
            writeXRefTable(rows, trailer: tr, size: next, to: &out)
        }
        out.append(contentsOf: "startxref\n\(xref)\n%%EOF\n".utf8)
        return Output(data: out, offsets: offsets)
    }

    private func runs(_ nums: [Int]) -> [ClosedRange<Int>] {
        var out: [ClosedRange<Int>] = []
        for n in nums {
            if let l = out.last, l.upperBound + 1 == n { out[out.count - 1] = l.lowerBound...n } else { out.append(n...n) }
        }
        return out
    }

    private func writeXRefTable(_ rows: [Int: PDFFile.Entry], trailer: PDFDict, size: Int, to out: inout Data) {
        var s = "xref\n"
        for r in runs(rows.keys.sorted()) {
            s += "\(r.lowerBound) \(r.count)\n"
            for n in r {
                if case .offset(let o, let g)? = rows[n] {
                    s += String(format: "%010d %05d n \n", o, g)
                } else {
                    s += n == 0 ? "0000000000 65535 f \n" : "0000000000 00001 f \n"
                }
            }
        }
        out.append(contentsOf: s.utf8)
        var t = trailer
        t["Size"] = .int(size)
        out.append(contentsOf: "trailer\n".utf8)
        PDFSyntax.append(.dict(t), to: &out)
        out.append(10)
    }

    private func writeXRefStream(
        _ rows: [Int: PDFFile.Entry], trailer: PDFDict, num: Int, at start: Int, relativeTo b: Int,
        to out: inout Data
    ) {
        var rows = rows
        rows[num] = .offset(start - b, gen: 0)
        let ranges = runs(rows.keys.sorted())
        let w = start > 0xFFFF_FFFF ? 8 : 4
        var body = Data()
        func put(_ v: Int, _ n: Int) { for i in (0..<n).reversed() { body.append(UInt8(truncatingIfNeeded: v >> (i * 8))) } }
        for r in ranges {
            for n in r {
                switch rows[n]! {
                case .free:
                    put(0, 1)
                    put(0, w)
                    put(n == 0 ? 65535 : 1, 2)
                case .offset(let o, let g):
                    put(1, 1)
                    put(o, w)
                    put(g, 2)
                case .compressed(let s, let i):
                    put(2, 1)
                    put(s, w)
                    put(i, 2)
                }
            }
        }
        var d = trailer
        d["Type"] = .name("XRef")
        d["Size"] = .int(num + 1)
        d["W"] = .array([.int(1), .int(w), .int(2)])
        d["Index"] = .array(ranges.flatMap { [.int($0.lowerBound), .int($0.count)] })
        d["Filter"] = .name("FlateDecode")
        emit(.stream(PDFStream(dict: d, raw: Zlib.deflate(body))), num: num, gen: 0, sec: nil, to: &out)
    }
}
