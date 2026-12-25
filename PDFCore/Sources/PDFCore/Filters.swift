import Foundation
import zlib

enum Zlib {
    /// Tolerant decompression that returns whatever it recovered from a truncated stream.
    static func inflate(_ d: Data, limit: Int = 1 << 30) -> Data? {
        if d.isEmpty { return Data() }
        if let r = run(d, wbits: 15, limit: limit), !r.isEmpty { return r }
        return d.count > 2 ? run(d.dropFirst(2), wbits: -15, limit: limit) : nil
    }

    private static func run(_ d: Data, wbits: Int32, limit: Int) -> Data? {
        var z = z_stream()
        guard inflateInit2_(&z, wbits, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&z) }
        var out = Data()
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        return d.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Data? in
            z.next_in = UnsafeMutablePointer(mutating: src.bindMemory(to: UInt8.self).baseAddress!)
            z.avail_in = uInt(d.count)
            while out.count < limit {
                let (st, n): (Int32, Int) = chunk.withUnsafeMutableBufferPointer { b in
                    z.next_out = b.baseAddress
                    z.avail_out = uInt(b.count)
                    let s = zlib.inflate(&z, Z_NO_FLUSH)
                    return (s, b.count - Int(z.avail_out))
                }
                out.append(contentsOf: chunk[0..<n])
                if st == Z_STREAM_END { return out }
                if st != Z_OK || (n == 0 && z.avail_in == 0) { return out.isEmpty ? nil : out }
            }
            return out
        }
    }

    static func deflate(_ d: Data, level: Int32 = 9) -> Data {
        var n = compressBound(uLong(d.count))
        var out = Data(count: Int(n))
        _ = out.withUnsafeMutableBytes { o in
            d.withUnsafeBytes { s in
                compress2(
                    o.bindMemory(to: UInt8.self).baseAddress!, &n,
                    s.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(bitPattern: 1)!, uLong(d.count), level)
            }
        }
        return out.prefix(Int(n))
    }
}

enum Filters {
    static func names(_ dict: PDFDict, resolve: (PDFObject?) -> PDFObject?) -> [String] {
        switch resolve(dict["Filter"] ?? dict["F"]) {
        case .name(let n)?: [n]
        case .array(let a)?: a.compactMap { resolve($0)?.nameValue }
        default: []
        }
    }

    /// Full decoding, or nil if the chain has image or unsupported filters.
    static func decode(_ s: PDFStream, resolve: (PDFObject?) -> PDFObject?) -> Data? {
        let names = names(s.dict, resolve: resolve)
        let parms: [PDFDict?] =
            switch resolve(s.dict["DecodeParms"] ?? s.dict["DP"]) {
            case .dict(let d)?: [d]
            case .array(let a)?: a.map { resolve($0)?.dictValue }
            default: []
            }
        var data = s.raw
        for (i, n) in names.enumerated() {
            let p = i < parms.count ? parms[i] : nil
            func int(_ k: String, _ def: Int) -> Int { resolve(p?[k])?.intValue ?? def }
            switch n {
            case "FlateDecode", "Fl":
                guard let d = Zlib.inflate(data) else { return nil }
                data = predictor(d, int("Predictor", 1), int("Colors", 1), int("BitsPerComponent", 8), int("Columns", 1))
            case "LZWDecode", "LZW":
                data = predictor(
                    lzw(data, early: int("EarlyChange", 1)), int("Predictor", 1), int("Colors", 1),
                    int("BitsPerComponent", 8), int("Columns", 1))
            case "ASCIIHexDecode", "AHx":
                var lx = Lexer(ByteBuffer(Data([0x3C]) + data))
                data = lx.hexString()
            case "ASCII85Decode", "A85": data = ascii85(data)
            case "RunLengthDecode", "RL": data = runLength(data)
            case "Crypt": break
            default: return nil
            }
        }
        return data
    }

    static func predictor(_ d: Data, _ pred: Int, _ colors: Int, _ bpc: Int, _ cols: Int) -> Data {
        guard pred > 1, colors > 0, bpc > 0, cols > 0, colors < 64, bpc <= 32, cols < 1 << 24 else { return d }
        let bpp = max(1, colors * bpc / 8)
        let row = (colors * bpc * cols + 7) / 8
        var src = [UInt8](d)
        if pred == 2 {
            guard bpc == 8 else { return d }
            for r in stride(from: 0, to: src.count, by: row) where r + row <= src.count && row > bpp {
                for i in (r + bpp)..<(r + row) { src[i] = src[i] &+ src[i - bpp] }
            }
            return Data(src)
        }
        var out = [UInt8]()
        out.reserveCapacity(src.count)
        var prev = [UInt8](repeating: 0, count: row)
        var cur = prev
        var i = 0
        while i < src.count {
            let ft = src[i]
            i += 1
            let n = min(row, src.count - i)
            if n <= 0 { break }
            for x in 0..<n {
                let a = x >= bpp ? Int(cur[x - bpp]) : 0
                let b = Int(prev[x])
                let c = x >= bpp ? Int(prev[x - bpp]) : 0
                let add: Int
                switch ft {
                case 1: add = a
                case 2: add = b
                case 3: add = (a + b) / 2
                case 4:
                    let p = a + b - c
                    let pa = abs(p - a)
                    let pb = abs(p - b)
                    let pc = abs(p - c)
                    add = pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
                default: add = 0
                }
                cur[x] = UInt8((Int(src[i + x]) + add) & 0xFF)
            }
            out.append(contentsOf: cur[0..<n])
            prev = cur
            i += n
        }
        return Data(out)
    }

    static func ascii85(_ d: Data) -> Data {
        var out = Data()
        var acc: UInt32 = 0
        var n = 0
        for c in d {
            if isPDFSpace(c) { continue }
            if c == 0x7E { break }
            if c == 0x7A, n == 0 {
                out.append(contentsOf: [0, 0, 0, 0])
                continue
            }
            guard c >= 0x21, c <= 0x75 else { continue }
            acc = acc &* 85 &+ UInt32(c - 0x21)
            n += 1
            if n == 5 {
                for s in [24, 16, 8, 0] { out.append(UInt8(truncatingIfNeeded: acc >> UInt32(s))) }
                acc = 0
                n = 0
            }
        }
        if n > 1 {
            for _ in n..<5 { acc = acc &* 85 &+ 84 }
            for s in [24, 16, 8, 0].prefix(n - 1) { out.append(UInt8(truncatingIfNeeded: acc >> UInt32(s))) }
        }
        return out
    }

    static func runLength(_ d: Data) -> Data {
        let b = [UInt8](d)
        var out = Data()
        var i = 0
        while i < b.count, b[i] != 128 {
            let l = Int(b[i])
            i += 1
            if l < 128 {
                out.append(contentsOf: b[i..<min(b.count, i + l + 1)])
                i += l + 1
            } else if i < b.count {
                out.append(contentsOf: repeatElement(b[i], count: 257 - l))
                i += 1
            }
        }
        return out
    }

    static func lzw(_ d: Data, early: Int) -> Data {
        var out = Data()
        var table: [[UInt8]] = []
        func reset() { table = (0..<256).map { [UInt8($0)] } + [[], []] }
        reset()
        var bits = 9
        var acc = 0
        var nb = 0
        var prev: [UInt8]?
        for byte in d {
            acc = acc << 8 | Int(byte)
            nb += 8
            while nb >= bits {
                let code = (acc >> (nb - bits)) & ((1 << bits) - 1)
                nb -= bits
                acc &= (1 << nb) - 1
                if code == 256 {
                    reset()
                    bits = 9
                    prev = nil
                    continue
                }
                if code == 257 { return out }
                var entry: [UInt8]
                if code < table.count { entry = table[code] } else if let p = prev { entry = p + [p[0]] } else { return out }
                out.append(contentsOf: entry)
                if let p = prev, table.count < 4096 { table.append(p + [entry[0]]) }
                prev = entry
                entry = []
                let n = table.count + early
                bits = n >= 2048 ? 12 : n >= 1024 ? 11 : n >= 512 ? 10 : 9
            }
        }
        return out
    }
}
