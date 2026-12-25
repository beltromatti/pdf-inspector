import Foundation

/// Indirect reference to a PDF object (`12 0 R`).
public struct ObjRef: Hashable, Sendable, Comparable, CustomStringConvertible {
    public var num: Int
    public var gen: Int
    public init(_ num: Int, _ gen: Int = 0) {
        self.num = num
        self.gen = gen
    }
    public static func < (a: ObjRef, b: ObjRef) -> Bool { (a.num, a.gen) < (b.num, b.gen) }
    public var description: String { "\(num) \(gen) R" }
}

/// PDF dictionary that keeps the original key order.
public struct PDFDict: Equatable, Sendable {
    public private(set) var keys: [String] = []
    private var storage: [String: PDFObject] = [:]

    public init() {}
    public init(_ pairs: [(String, PDFObject)]) { for (k, v) in pairs { self[k] = v } }

    public var isEmpty: Bool { keys.isEmpty }
    public var count: Int { keys.count }

    public subscript(_ key: String) -> PDFObject? {
        get { storage[key] }
        set {
            if let newValue {
                if storage.updateValue(newValue, forKey: key) == nil { keys.append(key) }
            } else if storage.removeValue(forKey: key) != nil {
                keys.removeAll { $0 == key }
            }
        }
    }

    public var pairs: [(key: String, value: PDFObject)] { keys.map { ($0, storage[$0]!) } }

    public static func == (a: PDFDict, b: PDFDict) -> Bool { a.storage == b.storage }
}

extension PDFDict: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, PDFObject)...) { self.init(elements) }
}

public struct PDFStream: Equatable, Sendable {
    public var dict: PDFDict
    /// Data still encoded as in the file, but already decrypted.
    public var raw: Data
    public init(dict: PDFDict, raw: Data) {
        self.dict = dict
        self.raw = raw
    }
}

public indirect enum PDFObject: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case real(Double)
    case string(Data, hex: Bool)
    case name(String)
    case array([PDFObject])
    case dict(PDFDict)
    case stream(PDFStream)
    case ref(ObjRef)

    public var intValue: Int? {
        switch self {
        case .int(let i): i
        case .real(let d) where d.isFinite && abs(d) < 1e15: Int(d)
        default: nil
        }
    }
    public var doubleValue: Double? {
        switch self {
        case .int(let i): Double(i)
        case .real(let d): d
        default: nil
        }
    }
    public var boolValue: Bool? { if case .bool(let b) = self { b } else { nil } }
    public var nameValue: String? { if case .name(let n) = self { n } else { nil } }
    public var stringData: Data? { if case .string(let d, _) = self { d } else { nil } }
    public var textValue: String? { if case .string(let d, _) = self { PDFText.decode(d) } else { nil } }
    public var arrayValue: [PDFObject]? { if case .array(let a) = self { a } else { nil } }
    public var refValue: ObjRef? { if case .ref(let r) = self { r } else { nil } }
    public var streamValue: PDFStream? { if case .stream(let s) = self { s } else { nil } }
    /// The dictionary, even when the object is a stream.
    public var dictValue: PDFDict? {
        switch self {
        case .dict(let d): d
        case .stream(let s): s.dict
        default: nil
        }
    }
    public var isNull: Bool { if case .null = self { true } else { false } }

    public static func text(_ s: String) -> PDFObject { .string(PDFText.encode(s), hex: false) }

    /// Visits every reference contained directly in the object.
    public func forEachRef(_ body: (ObjRef) -> Void) {
        switch self {
        case .ref(let r): body(r)
        case .array(let a): a.forEach { $0.forEachRef(body) }
        case .dict(let d): d.pairs.forEach { $0.value.forEachRef(body) }
        case .stream(let s): s.dict.pairs.forEach { $0.value.forEachRef(body) }
        default: break
        }
    }

    public func mapRefs(_ f: (ObjRef) -> PDFObject) -> PDFObject {
        switch self {
        case .ref(let r): return f(r)
        case .array(let a): return .array(a.map { $0.mapRefs(f) })
        case .dict(let d): return .dict(PDFDict(d.pairs.map { ($0.key, $0.value.mapRefs(f)) }))
        case .stream(let s):
            return .stream(PDFStream(dict: PDFDict(s.dict.pairs.map { ($0.key, $0.value.mapRefs(f)) }), raw: s.raw))
        default: return self
        }
    }
}

public enum PDFError: LocalizedError, Equatable {
    case notPDF
    case damaged(String)
    case passwordRequired
    case unsupportedEncryption(String)
    case syntax(String)
    case signing(String)
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .notPDF: L("The file is not a PDF.")
        case .damaged(let s): L("Damaged PDF: \(s)")
        case .passwordRequired: L("The document is password protected.")
        case .unsupportedEncryption(let s): L("Unsupported encryption: \(s)")
        case .syntax(let s): L("Syntax error: \(s)")
        case .signing(let s): s
        case .io(let s): s
        }
    }
}

// MARK: - Text strings

public enum PDFText {
    /// PDFDocEncoding characters that differ from Latin-1.
    static let docEncodingHigh: [UInt8: UInt32] = [
        0x18: 0x02D8, 0x19: 0x02C7, 0x1A: 0x02C6, 0x1B: 0x02D9, 0x1C: 0x02DD, 0x1D: 0x02DB, 0x1E: 0x02DA, 0x1F: 0x02DC,
        0x80: 0x2022, 0x81: 0x2020, 0x82: 0x2021, 0x83: 0x2026, 0x84: 0x2014, 0x85: 0x2013, 0x86: 0x0192, 0x87: 0x2044,
        0x88: 0x2039, 0x89: 0x203A, 0x8A: 0x2212, 0x8B: 0x2030, 0x8C: 0x201E, 0x8D: 0x201C, 0x8E: 0x201D, 0x8F: 0x2018,
        0x90: 0x2019, 0x91: 0x201A, 0x92: 0x2122, 0x93: 0xFB01, 0x94: 0xFB02, 0x95: 0x0141, 0x96: 0x0152, 0x97: 0x0160,
        0x98: 0x0178, 0x99: 0x017D, 0x9A: 0x0131, 0x9B: 0x0142, 0x9C: 0x0153, 0x9D: 0x0161, 0x9E: 0x017E, 0xA0: 0x20AC,
    ]

    public static func decode(_ data: Data) -> String {
        let b = [UInt8](data)
        if b.count >= 2, b[0] == 0xFE, b[1] == 0xFF {
            return stripLanguageEscapes(String(decoding: utf16(b.dropFirst(2), bigEndian: true), as: UTF16.self))
        }
        if b.count >= 2, b[0] == 0xFF, b[1] == 0xFE {
            return stripLanguageEscapes(String(decoding: utf16(b.dropFirst(2), bigEndian: false), as: UTF16.self))
        }
        if b.count >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF {
            return String(decoding: b.dropFirst(3), as: UTF8.self)
        }
        var out = String.UnicodeScalarView()
        for c in b { out.append(Unicode.Scalar(docEncodingHigh[c] ?? UInt32(c)) ?? "?") }
        return String(out)
    }

    /// Plain ASCII when possible, otherwise UTF-16BE with a BOM, the most compatible form.
    public static func encode(_ s: String) -> Data {
        if s.utf8.allSatisfy({ ($0 >= 0x20 && $0 < 0x7F) || $0 == 10 || $0 == 13 || $0 == 9 }) { return Data(s.utf8) }
        var d = Data([0xFE, 0xFF])
        for u in s.utf16 {
            d.append(UInt8(u >> 8))
            d.append(UInt8(u & 0xFF))
        }
        return d
    }

    static func utf16(_ bytes: some Collection<UInt8>, bigEndian: Bool) -> [UInt16] {
        let b = Array(bytes)
        return stride(from: 0, to: b.count - 1, by: 2).map { (i: Int) -> UInt16 in
            let first = UInt16(b[i])
            let second = UInt16(b[i + 1])
            return bigEndian ? first << 8 | second : second << 8 | first
        }
    }

    private static func stripLanguageEscapes(_ s: String) -> String {
        guard s.contains("\u{1B}") else { return s }
        return s.split(separator: "\u{1B}", omittingEmptySubsequences: false).enumerated()
            .filter { $0.offset % 2 == 0 }.map { String($0.element) }.joined()
    }
}
