import AppKit
import CoreText
import XCTest

@testable import PDFCore

/// Writes realistic documents for trying the interface and taking screenshots.
/// Run with PDFCORE_DEMO=1. Add PDFCORE_NET=1 to include real timestamps.
final class DemoDocuments: XCTestCase {
    private let page = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)

    private func text(_ string: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .black)
        -> NSAttributedString
    {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = size * 0.35
        style.paragraphSpacing = size * 0.9
        return NSAttributedString(
            string: string,
            attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style])
    }

    private func draw(_ string: NSAttributedString, in rect: CGRect, _ context: CGContext) {
        let setter = CTFramesetterCreateWithAttributedString(string)
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: rect, transform: nil), nil), context)
    }

    private func document(title: String, author: String, app: String, pages: Int, draw: (CGContext, Int) -> Void) -> Data {
        let data = NSMutableData()
        var box = page
        let info = [kCGPDFContextTitle: title, kCGPDFContextAuthor: author, kCGPDFContextCreator: app] as CFDictionary
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, info)!
        for index in 0..<pages {
            context.beginPDFPage(nil)
            draw(context, index)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private let paragraph = """
        This report looks back at the year and sets out what comes next. Revenue grew in every region, the new workshop \
        opened on schedule and customer satisfaction reached its highest level since we started measuring it.
        The following pages cover results, people and plans in more detail.
        """

    private func report() -> Data {
        let chapters = ["Annual Report", "Highlights", "Results", "People", "Sustainability", "Outlook"]
        return document(title: "Annual Report 2026", author: "Emma Clarke", app: "Pages", pages: chapters.count) {
            context, index in
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let colors = [
                CGColor(srgbRed: 0.10, green: 0.25, blue: 0.85, alpha: 1), CGColor(srgbRed: 0.36, green: 0.70, blue: 1, alpha: 1),
            ]
            let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
            let height: CGFloat = index == 0 ? 520 : 170
            context.saveGState()
            context.clip(to: CGRect(x: 0, y: page.height - height, width: page.width, height: height))
            context.drawLinearGradient(
                gradient, start: CGPoint(x: 0, y: page.height), end: CGPoint(x: page.width, y: page.height - height),
                options: .drawsAfterEndLocation)
            if index == 0 {
                context.setFillColor(CGColor(gray: 1, alpha: 0.12))
                context.fillEllipse(in: CGRect(x: 300, y: 380, width: 420, height: 420))
                context.fillEllipse(in: CGRect(x: 380, y: 560, width: 300, height: 300))
            }
            context.restoreGState()
            self.draw(
                text(chapters[index], size: index == 0 ? 50 : 34, weight: .bold, color: .white),
                in: CGRect(x: 56, y: page.height - height + 20, width: 480, height: index == 0 ? 130 : 70), context)
            if index == 0 {
                self.draw(
                    text("2026", size: 24, weight: .medium, color: .white),
                    in: CGRect(x: 56, y: page.height - height + 20, width: 480, height: 62), context)
            }
            self.draw(
                text(paragraph, size: 13, color: .darkGray),
                in: CGRect(x: 56, y: page.height - height - 220, width: 480, height: 180), context)
        }
    }

    private func agreement() -> Data {
        let clauses = """
            1. Scope. The Supplier provides design and maintenance services as described in Annex A.
            2. Term. This agreement starts on 1 January 2027 and lasts twelve months.
            3. Fees. The Client pays the agreed monthly fee within thirty days of each invoice.
            4. Confidentiality. Both parties keep confidential any information marked as such.
            5. Termination. Either party may end this agreement with sixty days of written notice.
            """
        return document(title: "Service Agreement", author: "Olivia Martin", app: "Pages", pages: 2) { context, index in
            draw(
                text(index == 0 ? "Service Agreement" : "Annex A", size: 28, weight: .bold),
                in: CGRect(x: 64, y: 720, width: 460, height: 50), context)
            context.setFillColor(CGColor(srgbRed: 0.10, green: 0.36, blue: 0.86, alpha: 1))
            context.fill(CGRect(x: 64, y: 712, width: 60, height: 3))
            draw(text(clauses, size: 12.5, color: .darkGray), in: CGRect(x: 64, y: 330, width: 468, height: 350), context)
        }
    }

    func testDemoDocuments() async throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["PDFCORE_DEMO"] != nil)
        func save(_ data: Data, _ name: String) throws { try data.write(to: CoreTests.out.appending(path: name)) }

        // An unsigned report with rich metadata and a few things worth flagging
        let file = try PDFFile(data: report())
        let original = DocumentState(file: file)
        var state = original
        state.syncXMPFromInfo()
        state.set(.subject, "Results, people and plans")
        state.set(.keywords, "report; 2026; finance; strategy")
        state.set(.created, date: PDFDate("D:20260914093000+02'00'"))
        state.set(.modified, date: PDFDate("D:20261218164512+01'00'"))
        state.setInfo("Department", "Corporate Communications")
        state.setInfo("Project", "AR-2026")
        state.setInfo("Producer", "Acme PDF Library 4.2")
        state.xmp?.set(NS.xmpRights, "Marked", "True")
        state.xmp?.set(NS.xmpRights, "UsageTerms", "Internal use only")
        state.xmp?.set(NS.xmpMM, "DocumentID", "uuid:4f2c0c1e-7b1d-4a55-9d0e-2f6f1f0b7a11")
        let history = [("created", "2026-09-14T09:30:00+02:00"), ("saved", "2026-12-18T16:45:12+01:00")].map { action, when in
            var item = XMPNode.text("")
            item.value = .structure(
                [("action", action), ("when", when), ("softwareAgent", "Pages 15")].map {
                    XMPNode(ns: NS.stEvt, prefix: "stEvt", name: $0.0, value: .simple($0.1))
                })
            return item
        }
        state.xmp?.nodes.append(XMPNode(ns: NS.xmpMM, prefix: "xmpMM", name: "History", value: .array(.seq, history)))
        state.catalog["Lang"] = .text("en-GB")
        state.catalog["OpenAction"] = .dict(["S": .name("JavaScript"), "JS": .text("app.alert('Welcome');")])
        state.attachments = [
            Attachment(
                name: "figures.csv", data: Data("item,amount\nrevenue,1200\n".utf8), mime: "text/csv",
                creation: PDFDate("D:20261201100000+01'00'"), modified: PDFDate("D:20261210120000+01'00'"))
        ]
        state.labels = [PageLabelRange(start: 0, style: .romanLower), PageLabelRange(start: 1, style: .decimal)]
        try save(PDFSaver.save(file: file, original: original, edited: state), "Annual Report 2026.pdf")

        // A contract signed with a visible stamp, then touched again
        var options = SigningOptions(credential: CoreTests.signer)
        options.reason = "I agree to the terms"
        options.location = "Milan"
        options.appearance = SignatureAppearance(
            page: 0, rect: CGRect(x: 330, y: 150, width: 200, height: 62), title: "Olivia Martin",
            lines: ["Digitally signed", "I agree to the terms", "Milan"])
        let server = environment["PDFCORE_NET"] != nil ? TimestampServer(url: URL(string: TimestampServer.presets[0].url)!) : nil
        options.timestamp = server
        var signed = try await Signatures.sign(agreement(), options: options)
        if let server {
            signed = try await Signatures.timestamp(signed, server: server)
            signed = try await Revocation.addLTV(signed).data
        }
        try save(signed, "Service Agreement.pdf")
    }
}
