import Foundation

/// Date with an explicit time zone, convertible to PDF (`D:…`) and XMP (ISO 8601) syntax.
public struct PDFDate: Hashable, Sendable {
    public var date: Date
    /// Minutes from UTC, or nil when the document does not state a time zone.
    public var offset: Int?

    public init(_ date: Date, offset: Int? = TimeZone.current.secondsFromGMT() / 60) {
        self.date = date
        self.offset = offset
    }

    /// Now, to the second, in the current time zone and with daylight saving applied.
    public static func now() -> PDFDate { local(Date()) }
    public static func local(_ d: Date) -> PDFDate {
        PDFDate(
            Date(timeIntervalSince1970: d.timeIntervalSince1970.rounded(.down)),
            offset: TimeZone.current.secondsFromGMT(for: d) / 60)
    }

    public var timeZone: TimeZone {
        offset.flatMap { TimeZone(secondsFromGMT: $0 * 60) } ?? .current
    }

    /// Accepts both PDF and ISO 8601 formats, including partial dates.
    public init?(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        if s.count >= 5, s.dropFirst(4).first == "-", let d = Self.iso(s) {
            self = d
            return
        }
        guard let d = Self.pdf(s) else { return nil }
        self = d
    }

    private static func build(_ f: [Int], offset: Int?, fraction: Double = 0) -> PDFDate? {
        var c = DateComponents()
        c.year = f[0]
        c.month = f.count > 1 ? f[1] : 1
        c.day = f.count > 2 ? f[2] : 1
        c.hour = f.count > 3 ? f[3] : 0
        c.minute = f.count > 4 ? f[4] : 0
        c.second = f.count > 5 ? f[5] : 0
        guard f[0] > 0, (1...12).contains(c.month!), (1...31).contains(c.day!), (0...24).contains(c.hour!),
            (0...59).contains(c.minute!), (0...60).contains(c.second!)
        else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = offset.flatMap { TimeZone(secondsFromGMT: $0 * 60) } ?? .current
        return cal.date(from: c).map { PDFDate($0.addingTimeInterval(fraction), offset: offset) }
    }

    private static func pdf(_ raw: String) -> PDFDate? {
        var s = Substring(raw)
        if s.hasPrefix("D:") { s = s.dropFirst(2) }
        let digits = s.prefix { $0.isASCII && $0.isNumber }
        guard digits.count >= 4, let y = Int(digits.prefix(4)) else { return nil }
        var f = [y]
        var rest = digits.dropFirst(4)
        while rest.count >= 2, f.count < 6 {
            f.append(Int(rest.prefix(2))!)
            rest = rest.dropFirst(2)
        }
        return build(f, offset: zone(s.dropFirst(digits.count)))
    }

    private static func iso(_ s: String) -> PDFDate? {
        let halves = s.split(whereSeparator: { $0 == "T" || $0 == " " }).map(String.init)
        guard let first = halves.first else { return nil }
        var f = first.split(separator: "-").compactMap { Int($0) }
        guard !f.isEmpty, f.count <= 3 else { return nil }
        while f.count < 3 { f.append(1) }
        guard halves.count > 1 else { return build(f, offset: nil) }
        let t = halves[1...].joined()
        let clock = t.prefix { $0.isNumber || $0 == ":" || $0 == "." }
        let parts = clock.split(separator: ":")
        guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        let sec = parts.count > 2 ? Double(parts[2]) ?? 0 : 0
        return build(f + [h, m, Int(sec)], offset: zone(t.dropFirst(clock.count)), fraction: sec - sec.rounded(.down))
    }

    private static func zone(_ z: Substring) -> Int? {
        guard let c = z.first else { return nil }
        if c == "Z" || c == "z" { return 0 }
        guard c == "+" || c == "-" else { return nil }
        let d = z.dropFirst().filter { $0.isNumber }
        guard d.count >= 2, let h = Int(d.prefix(2)), h < 24 else { return nil }
        let m = Int(d.dropFirst(2).prefix(2)) ?? 0
        return (c == "-" ? -1 : 1) * (h * 60 + m)
    }

    private var fields: DateComponents {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    }

    public var pdfString: String {
        let c = fields
        let base = String(format: "D:%04d%02d%02d%02d%02d%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
        guard let o = offset else { return base }
        return o == 0 ? base + "Z" : base + String(format: "%@%02d'%02d'", o < 0 ? "-" : "+", abs(o) / 60, abs(o) % 60)
    }

    public var isoString: String {
        let c = fields
        let base = String(format: "%04d-%02d-%02dT%02d:%02d:%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
        guard let o = offset else { return base }
        return o == 0 ? base + "Z" : base + String(format: "%@%02d:%02d", o < 0 ? "-" : "+", abs(o) / 60, abs(o) % 60)
    }
}
