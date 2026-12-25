import Foundation

/// Immutable buffer with a stable pointer that avoids bounds checks and copies while parsing.
final class ByteBuffer: @unchecked Sendable {
    let data: Data
    private let ns: NSData
    let p: UnsafePointer<UInt8>
    let count: Int

    init(_ d: Data) {
        data = d
        ns = d as NSData
        count = ns.length
        p = count > 0 ? ns.bytes.assumingMemoryBound(to: UInt8.self) : UnsafePointer(bitPattern: 1)!
    }

    @inline(__always) func at(_ i: Int) -> UInt8 { i >= 0 && i < count ? p[i] : 0 }

    func slice(_ from: Int, _ to: Int) -> Data {
        let a = max(0, min(from, count))
        let b = max(a, min(to, count))
        return Data(bytes: p + a, count: b - a)
    }

    func find(_ needle: String, from: Int, to: Int? = nil) -> Int? {
        let n = Array(needle.utf8)
        let end = min(to ?? count, count)
        guard from >= 0, end - from >= n.count, !n.isEmpty else { return nil }
        return n.withUnsafeBufferPointer { nb in
            guard let r = memmem(p + from, end - from, nb.baseAddress!, n.count) else { return nil }
            return r.assumingMemoryBound(to: UInt8.self) - UnsafeMutablePointer(mutating: p)
        }
    }

    func findLast(_ needle: String, before: Int) -> Int? {
        let n = Array(needle.utf8)
        var i = min(before, count) - n.count
        while i >= 0 {
            if p[i] == n[0], memcmp(p + i, n, n.count) == 0 { return i }
            i -= 1
        }
        return nil
    }

    func matches(_ s: String, at i: Int) -> Bool {
        let n = Array(s.utf8)
        return i >= 0 && i + n.count <= count && memcmp(p + i, n, n.count) == 0
    }
}

@inline(__always) func isPDFSpace(_ c: UInt8) -> Bool { c == 32 || c == 10 || c == 13 || c == 9 || c == 12 || c == 0 }
@inline(__always) func isPDFDelimiter(_ c: UInt8) -> Bool {
    switch c {
    case 0x28, 0x29, 0x3C, 0x3E, 0x5B, 0x5D, 0x7B, 0x7D, 0x2F, 0x25: true
    default: false
    }
}
@inline(__always) func hexNibble(_ c: UInt8) -> UInt8? {
    switch c {
    case 0x30...0x39: c - 0x30
    case 0x41...0x46: c - 0x41 + 10
    case 0x61...0x66: c - 0x61 + 10
    default: nil
    }
}

struct Lexer {
    let buf: ByteBuffer
    var pos: Int
    private var depth = 0

    init(_ buf: ByteBuffer, at pos: Int = 0) {
        self.buf = buf
        self.pos = pos
    }

    var atEnd: Bool { pos >= buf.count }

    mutating func skipSpace() {
        while pos < buf.count {
            let c = buf.p[pos]
            if isPDFSpace(c) {
                pos += 1
            } else if c == 0x25 {
                while pos < buf.count, buf.p[pos] != 10, buf.p[pos] != 13 { pos += 1 }
            } else {
                return
            }
        }
    }

    /// Consumes a keyword if it is present at the current position.
    mutating func accept(_ kw: String) -> Bool {
        skipSpace()
        guard buf.matches(kw, at: pos) else { return false }
        pos += kw.utf8.count
        return true
    }

    mutating func uint() -> Int? {
        skipSpace()
        var v = 0
        var n = 0
        while pos < buf.count, case let c = buf.p[pos], c >= 0x30, c <= 0x39, n < 18 {
            v = v * 10 + Int(c - 0x30)
            pos += 1
            n += 1
        }
        return n > 0 ? v : nil
    }

    mutating func object() throws -> PDFObject {
        skipSpace()
        guard pos < buf.count else { throw PDFError.syntax(L("unexpected end of input")) }
        depth += 1
        defer { depth -= 1 }
        guard depth < 256 else { throw PDFError.syntax(L("nesting too deep")) }
        let c = buf.p[pos]
        switch c {
        case 0x2F: return .name(name())
        case 0x28: return .string(literalString(), hex: false)
        case 0x3C:
            if buf.at(pos + 1) == 0x3C { return .dict(try dictionary()) }
            return .string(hexString(), hex: true)
        case 0x5B:
            pos += 1
            var items: [PDFObject] = []
            while true {
                skipSpace()
                guard pos < buf.count else { throw PDFError.syntax(L("unterminated array")) }
                if buf.p[pos] == 0x5D {
                    pos += 1
                    return .array(items)
                }
                if buf.p[pos] == 0x3E || buf.matches("endobj", at: pos) { return .array(items) }
                items.append(try object())
            }
        case 0x2B, 0x2D, 0x2E, 0x30...0x39: return numberOrRef()
        default:
            let start = pos
            while pos < buf.count, !isPDFSpace(buf.p[pos]), !isPDFDelimiter(buf.p[pos]) { pos += 1 }
            if pos == start {
                pos += 1
                throw PDFError.syntax(L("unexpected character at offset \(start)"))
            }
            switch String(decoding: UnsafeBufferPointer(start: buf.p + start, count: pos - start), as: UTF8.self) {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            case let other: throw PDFError.syntax(L("unexpected keyword “\(other)”"))
            }
        }
    }

    mutating func name() -> String {
        pos += 1
        var bytes: [UInt8] = []
        while pos < buf.count {
            let c = buf.p[pos]
            if isPDFSpace(c) || isPDFDelimiter(c) { break }
            if c == 0x23, let h = hexNibble(buf.at(pos + 1)), let l = hexNibble(buf.at(pos + 2)) {
                bytes.append(h << 4 | l)
                pos += 3
            } else {
                bytes.append(c)
                pos += 1
            }
        }
        return String(validatingUTF8: bytes.map { CChar(bitPattern: $0) } + [0]) ?? String(bytes: bytes, encoding: .isoLatin1)!
    }

    mutating func literalString() -> Data {
        pos += 1
        var out: [UInt8] = []
        var level = 1
        while pos < buf.count {
            let c = buf.p[pos]
            pos += 1
            switch c {
            case 0x28:
                level += 1
                out.append(c)
            case 0x29:
                level -= 1
                if level == 0 { return Data(out) }
                out.append(c)
            case 0x0D:
                if buf.at(pos) == 10 { pos += 1 }
                out.append(10)
            case 0x5C:
                let e = buf.at(pos)
                pos += 1
                switch e {
                case 0x6E: out.append(10)
                case 0x72: out.append(13)
                case 0x74: out.append(9)
                case 0x62: out.append(8)
                case 0x66: out.append(12)
                case 0x0D: if buf.at(pos) == 10 { pos += 1 }
                case 0x0A: break
                case 0x30...0x37:
                    var v = Int(e - 0x30)
                    for _ in 0..<2 {
                        let d = buf.at(pos)
                        guard d >= 0x30, d <= 0x37 else { break }
                        v = v * 8 + Int(d - 0x30)
                        pos += 1
                    }
                    out.append(UInt8(v & 0xFF))
                default: out.append(e)
                }
            default: out.append(c)
            }
        }
        return Data(out)
    }

    mutating func hexString() -> Data {
        pos += 1
        var out = Data()
        var hi: UInt8?
        while pos < buf.count {
            let c = buf.p[pos]
            pos += 1
            if c == 0x3E { break }
            guard let n = hexNibble(c) else { continue }
            if let h = hi {
                out.append(h << 4 | n)
                hi = nil
            } else {
                hi = n
            }
        }
        if let h = hi { out.append(h << 4) }
        return out
    }

    mutating func dictionary() throws -> PDFDict {
        pos += 2
        var d = PDFDict()
        while true {
            skipSpace()
            guard pos < buf.count else { throw PDFError.syntax(L("unterminated dictionary")) }
            let c = buf.p[pos]
            if c == 0x3E {
                pos += buf.at(pos + 1) == 0x3E ? 2 : 1
                return d
            }
            if c == 0x2F {
                let k = name()
                skipSpace()
                if buf.at(pos) == 0x3E {
                    d[k] = .null
                    continue
                }
                let v = try object()
                if !v.isNull { d[k] = v }
            } else if buf.matches("endobj", at: pos) || buf.matches("stream", at: pos) {
                return d
            } else {
                _ = try? object()  // tolerate stray tokens
            }
        }
    }

    private mutating func numberOrRef() -> PDFObject {
        let start = pos
        var isReal = false
        if buf.p[pos] == 0x2B || buf.p[pos] == 0x2D { pos += 1 }
        while pos < buf.count {
            let c = buf.p[pos]
            if c == 0x2E { isReal = true } else if !(c >= 0x30 && c <= 0x39) && c != 0x2D { break }
            pos += 1
        }
        let text = String(decoding: UnsafeBufferPointer(start: buf.p + start, count: pos - start), as: UTF8.self)
        if isReal { return .real(Double(text) ?? 0) }
        guard let v = Int(text) else { return .real(Double(text) ?? 0) }
        // Look ahead for an indirect reference, "n g R"
        if v >= 0, buf.p[start] >= 0x30, isPDFSpace(buf.at(pos)) {
            var i = pos
            while i < buf.count, isPDFSpace(buf.p[i]) { i += 1 }
            var g = 0
            var n = 0
            while i < buf.count, case let c = buf.p[i], c >= 0x30, c <= 0x39, n < 6 {
                g = g * 10 + Int(c - 0x30)
                i += 1
                n += 1
            }
            if n > 0, isPDFSpace(buf.at(i)) {
                while i < buf.count, isPDFSpace(buf.p[i]) { i += 1 }
                if buf.at(i) == 0x52, i + 1 >= buf.count || isPDFSpace(buf.p[i + 1]) || isPDFDelimiter(buf.p[i + 1]) {
                    pos = i + 1
                    return .ref(ObjRef(v, g))
                }
            }
        }
        return .int(v)
    }
}

// MARK: - Serialization

public enum PDFSyntax {
    public static func parse(_ text: String) throws -> PDFObject {
        var lx = Lexer(ByteBuffer(Data(text.utf8)))
        let o = try lx.object()
        lx.skipSpace()
        guard lx.atEnd else { throw PDFError.syntax(L("extra text after the object")) }
        return o
    }

    static func number(_ d: Double) -> String {
        if d == d.rounded(), abs(d) < 1e15 { return String(Int(d)) }
        var s = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), d)
        while s.hasSuffix("0") { s.removeLast() }
        return s
    }

    static func appendName(_ n: String, to out: inout Data) {
        out.append(0x2F)
        for c in n.utf8 {
            if c <= 0x20 || c >= 0x7F || c == 0x23 || isPDFDelimiter(c) {
                out.append(contentsOf: String(format: "#%02X", c).utf8)
            } else {
                out.append(c)
            }
        }
    }

    static func appendString(_ d: Data, hex: Bool, to out: inout Data) {
        if hex {
            out.append(0x3C)
            out.append(contentsOf: d.hexString.utf8)
            out.append(0x3E)
            return
        }
        out.append(0x28)
        for c in d {
            switch c {
            case 0x28, 0x29, 0x5C:
                out.append(0x5C)
                out.append(c)
            case 13: out.append(contentsOf: [0x5C, 0x72])
            case 10: out.append(contentsOf: [0x5C, 0x6E])
            default: out.append(c)
            }
        }
        out.append(0x29)
    }

    /// `encrypt` transforms strings (nil writes them in the clear).
    static func append(_ o: PDFObject, to out: inout Data, encrypt: ((Data) -> Data)? = nil) {
        switch o {
        case .null: out.append(contentsOf: "null".utf8)
        case .bool(let b): out.append(contentsOf: (b ? "true" : "false").utf8)
        case .int(let i): out.append(contentsOf: String(i).utf8)
        case .real(let d): out.append(contentsOf: number(d).utf8)
        case .string(let d, let hex):
            if let encrypt { appendString(encrypt(d), hex: true, to: &out) } else { appendString(d, hex: hex, to: &out) }
        case .name(let n): appendName(n, to: &out)
        case .ref(let r): out.append(contentsOf: r.description.utf8)
        case .array(let a):
            out.append(0x5B)
            for (i, x) in a.enumerated() {
                if i > 0 { out.append(0x20) }
                append(x, to: &out, encrypt: encrypt)
            }
            out.append(0x5D)
        case .dict(let d): appendDict(d, to: &out, encrypt: encrypt)
        case .stream(let s): appendDict(s.dict, to: &out, encrypt: encrypt)
        }
    }

    static func appendDict(_ d: PDFDict, to out: inout Data, encrypt: ((Data) -> Data)?) {
        out.append(contentsOf: "<<".utf8)
        for (k, v) in d.pairs {
            appendName(k, to: &out)
            switch v {
            case .name, .string, .array, .dict: break
            default: out.append(0x20)
            }
            append(v, to: &out, encrypt: encrypt)
        }
        out.append(contentsOf: ">>".utf8)
    }

    /// Readable, indented form for the structure explorer.
    public static func pretty(_ o: PDFObject, indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent + 1)
        let end = String(repeating: "  ", count: indent)
        switch o {
        case .dict, .stream:
            let d = o.dictValue ?? PDFDict()
            if d.isEmpty { return "<< >>" }
            var lines: [String] = []
            for (k, v) in d.pairs {
                var n = Data()
                appendName(k, to: &n)
                lines.append(pad + String(decoding: n, as: UTF8.self) + " " + pretty(v, indent: indent + 1))
            }
            return "<<\n" + lines.joined(separator: "\n") + "\n" + end + ">>"
        case .array(let a):
            let flat = "[" + a.map { pretty($0, indent: indent + 1) }.joined(separator: " ") + "]"
            if flat.count < 90, !flat.contains("\n") { return flat }
            return "[\n" + a.map { pad + pretty($0, indent: indent + 1) }.joined(separator: "\n") + "\n" + end + "]"
        case .string(let d, let hex):
            let printable = d.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
            var out = Data()
            appendString(d, hex: hex || !printable, to: &out)
            return String(decoding: out, as: UTF8.self)
        default:
            var out = Data()
            append(o, to: &out)
            return String(decoding: out, as: UTF8.self)
        }
    }
}

extension Data {
    public var hexString: String {
        let digits = Array("0123456789ABCDEF".utf8)
        var out = [UInt8]()
        out.reserveCapacity(count * 2)
        for b in self {
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 15)])
        }
        return String(decoding: out, as: UTF8.self)
    }
    public init?(hexString: String) {
        var out = Data()
        var hi: UInt8?
        for c in hexString.utf8 where !isPDFSpace(c) && c != 0x3A {
            guard let n = hexNibble(c) else { return nil }
            if let h = hi {
                out.append(h << 4 | n)
                hi = nil
            } else {
                hi = n
            }
        }
        guard hi == nil else { return nil }
        self = out
    }
}
