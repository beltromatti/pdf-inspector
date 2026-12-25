import CoreGraphics
import CoreText
import Foundation
import ImageIO

public enum AppearanceBuilder {
    /// Draws the signature stamp, both in the PDF and in the app preview.
    public static func draw(_ a: SignatureAppearance, in ctx: CGContext, size: CGSize) {
        let full = CGRect(origin: .zero, size: size)
        let ink = CGColor(srgbRed: 0.09, green: 0.13, blue: 0.24, alpha: 1)
        let accent = CGColor(srgbRed: 0.10, green: 0.36, blue: 0.86, alpha: 1)
        let pad = max(3, min(size.width, size.height) * 0.09)
        if a.border {
            let r = min(6, size.height * 0.12)
            ctx.addPath(CGPath(roundedRect: full.insetBy(dx: 0.5, dy: 0.5), cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.setStrokeColor(accent.copy(alpha: 0.55)!)
            ctx.setLineWidth(0.8)
            ctx.strokePath()
        }
        var text = full.insetBy(dx: pad, dy: pad * 0.8)
        if let d = a.image, let src = CGImageSourceCreateWithData(d as CFData, nil),
            let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
        {
            let stacked = a.title.isEmpty && a.lines.isEmpty
            let box = stacked ? text : CGRect(x: text.minX, y: text.minY, width: text.width * 0.36, height: text.height)
            let k = min(box.width / CGFloat(img.width), box.height / CGFloat(img.height))
            let s = CGSize(width: CGFloat(img.width) * k, height: CGFloat(img.height) * k)
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(x: box.midX - s.width / 2, y: box.midY - s.height / 2, width: s.width, height: s.height))
            if stacked { return }
            text.origin.x = box.maxX + pad
            text.size.width = full.maxX - pad - text.minX
        }
        func attributed(_ pt: CGFloat) -> CFAttributedString {
            let s = NSMutableAttributedString()
            func add(_ t: String, _ size: CGFloat, bold: Bool, _ c: CGColor) {
                let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
                s.append(
                    NSAttributedString(
                        string: (s.length > 0 ? "\n" : "") + t,
                        attributes: [
                            NSAttributedString.Key(kCTFontAttributeName as String): font,
                            NSAttributedString.Key(kCTForegroundColorAttributeName as String): c,
                        ]))
            }
            if !a.title.isEmpty { add(a.title, pt * 1.25, bold: true, ink) }
            for l in a.lines where !l.isEmpty { add(l, pt, bold: false, ink.copy(alpha: 0.8)!) }
            return s
        }
        guard text.width > 4, text.height > 4 else { return }
        // Largest font size that fits the stamp
        var lo: CGFloat = 2
        var hi: CGFloat = 16
        for _ in 0..<12 {
            let mid = (lo + hi) / 2
            let fs = CTFramesetterCreateWithAttributedString(attributed(mid))
            let need = CTFramesetterSuggestFrameSizeWithConstraints(
                fs, CFRange(), nil, CGSize(width: text.width, height: .greatestFiniteMagnitude), nil)
            if need.height <= text.height { lo = mid } else { hi = mid }
        }
        let fs = CTFramesetterCreateWithAttributedString(attributed(lo))
        let need = CTFramesetterSuggestFrameSizeWithConstraints(
            fs, CFRange(), nil, CGSize(width: text.width, height: .greatestFiniteMagnitude), nil)
        let box = CGRect(x: text.minX, y: text.midY - need.height / 2 - 1, width: text.width, height: need.height + 2)
        CTFrameDraw(CTFramesetterCreateFrame(fs, CFRange(), CGPath(rect: box, transform: nil), nil), ctx)
    }

    /// Builds the appearance Form XObject by importing a page drawn with Core Graphics.
    static func form(_ a: SignatureAppearance, rotation: Int, in ed: PDFEditor) throws -> ObjRef {
        let r = ((rotation % 360) + 360) % 360
        let size = r % 180 == 0 ? a.rect.size : CGSize(width: a.rect.height, height: a.rect.width)
        let out = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: out), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw PDFError.signing(L("The signature could not be drawn."))
        }
        ctx.beginPDFPage(nil)
        draw(a, in: ctx, size: size)
        ctx.endPDFPage()
        ctx.closePDF()
        let src = try PDFFile(data: out as Data)
        guard let page = src.pages.first else { throw PDFError.signing(L("The signature could not be drawn.")) }

        var map: [Int: ObjRef] = [:]
        func copy(_ o: PDFObject) -> PDFObject {
            o.mapRefs { r in
                if let m = map[r.num] { return .ref(m) }
                guard let t = src.object(r.num) else { return .null }
                let m = ed.add(.null)
                map[r.num] = m
                ed.set(m.num, copy(t))
                return .ref(m)
            }
        }
        let c = src.resolve(page.dict["Contents"])
        let streams = c?.streamValue.map { [$0] } ?? c?.arrayValue?.compactMap { src.resolve($0)?.streamValue } ?? []
        let body = streams.compactMap(src.decoded).reduce(Data()) { $0 + $1 + Data([10]) }
        let m: [Double] =
            switch r {
            case 90: [0, 1, -1, 0, 0, 0]
            case 180: [-1, 0, 0, -1, 0, 0]
            case 270: [0, -1, 1, 0, 0, 0]
            default: [1, 0, 0, 1, 0, 0]
            }
        let d: PDFDict = [
            "Type": .name("XObject"), "Subtype": .name("Form"), "FormType": .int(1),
            "BBox": .array([0, 0, size.width, size.height].map { .real($0) }), "Matrix": .array(m.map { .real($0) }),
            "Resources": copy(src.resolve(page.dict["Resources"]) ?? .dict(PDFDict())), "Filter": .name("FlateDecode"),
        ]
        return ed.add(.stream(PDFStream(dict: d, raw: Zlib.deflate(body))))
    }
}
