import CoreText
import PDFKit
import XCTest

@testable import PDFCore

final class CoreTests: XCTestCase {
    static let out: URL = {
        let u = URL(
            fileURLWithPath: ProcessInfo.processInfo.environment["PDFCORE_OUT"] ?? NSTemporaryDirectory() + "pdfcore-tests")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    static func sample(
        pages: Int = 3,
        info: [CFString: Any] = [
            kCGPDFContextTitle: "Café test", kCGPDFContextAuthor: "Author Name", kCGPDFContextCreator: "Test",
        ]
    ) -> Data {
        let d = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let c = CGContext(consumer: CGDataConsumer(data: d)!, mediaBox: &box, info as CFDictionary)!
        for i in 1...pages {
            c.beginPDFPage(nil)
            let l = CTLineCreateWithAttributedString(
                NSAttributedString(string: "Test page \(i)", attributes: [.font: NSFont.systemFont(ofSize: 24)]))
            c.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(l, c)
            c.endPDFPage()
        }
        c.closePDF()
        return d as Data
    }

    func run(_ tool: String, _ args: [String]) -> String? {
        guard FileManager.default.isExecutableFile(atPath: tool) else { return nil }
        let p = Process()
        let o = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = o
        p.standardError = o
        try? p.run()
        let d = o.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
    func write(_ d: Data, _ n: String) -> URL {
        let u = Self.out.appending(path: n)
        try! d.write(to: u)
        return u
    }

    static let signer: SigningCredential = {
        var r = Certificate.Request()
        r.name = "Olivia Martin"
        r.organization = "Example Ltd"
        r.email = "olivia@example.com"
        return try! .create(r, store: false)
    }()

    // MARK: Metadata

    func testDates() {
        XCTAssertEqual(PDFDate("D:20240229134501+02'00'")?.pdfString, "D:20240229134501+02'00'")
        XCTAssertEqual(PDFDate("D:20240229134501-05'30")?.isoString, "2024-02-29T13:45:01-05:30")
        XCTAssertEqual(PDFDate("2024-02-29T13:45:01.5Z")?.isoString, "2024-02-29T13:45:01Z")
        XCTAssertEqual(PDFDate("D:2024")?.pdfString, "D:20240101000000")
        XCTAssertEqual(PDFDate("2024-05")?.isoString, "2024-05-01T00:00:00")
        XCTAssertNil(PDFDate("yesterday"))
        XCTAssertNil(PDFDate("D:20241301"))
    }

    func testText() {
        for s in ["ascii (with) \\ parentheses", "naïve €", "日本 🎉", "new\nline"] {
            var d = Data()
            PDFSyntax.append(.text(s), to: &d)
            XCTAssertEqual(
                try PDFSyntax.parse(String(decoding: d, as: UTF8.self).isEmpty ? "null" : String(data: d, encoding: .isoLatin1)!)
                    .stringData.map { _ in s }, s)
            XCTAssertEqual(PDFText.decode(PDFText.encode(s)), s)
        }
    }

    func testEditMetadataBothModes() throws {
        let f = try PDFFile(data: Self.sample())
        for mode in [SaveMode.incremental, .rewrite] {
            let o = DocumentState(file: f)
            var e = o
            e.syncXMPFromInfo()
            e.set(.title, "New title: even nicer, déjà vu")
            e.set(.author, "Emma Clarke; Noah Reed")
            e.set(.keywords, "uno; due")
            e.set(.created, date: PDFDate("D:20010203040506+01'00'"))
            e.setInfo("Department", "Qualität & Co <1>")
            e.catalog["Lang"] = .text("it-IT")
            e.viewer["DisplayDocTitle"] = .bool(true)
            e.labels = [
                PageLabelRange(start: 0, style: .romanLower), PageLabelRange(start: 1, style: .decimal, prefix: "A-", first: 5),
            ]
            e.attachments.append(
                Attachment(name: "dåta.txt", data: Data("hello".utf8), mime: "text/plain", creation: .now(), modified: nil))
            e.pages[f.pages[1].ref.num] = ["Rotate": .int(90)]
            let d = try PDFSaver.save(file: f, original: o, edited: e, mode: mode)
            let u = write(d, "meta-\(mode).pdf")
            let g = try PDFFile(data: d)
            let r = DocumentState(file: g)
            XCTAssertFalse(g.wasRepaired)
            XCTAssertEqual(r.text(.title), "New title: even nicer, déjà vu")
            XCTAssertEqual(r.xmp?[NS.dc, "creator"]?.children?.count, 2)
            XCTAssertEqual(r.infoText("CreationDate"), "D:20010203040506+01'00'")
            XCTAssertEqual(r.xmpText(.created), "2001-02-03T04:05:06+01:00")
            XCTAssertEqual(r.infoText("Department"), "Qualität & Co <1>")
            XCTAssertEqual(r.conflicts, [])
            XCTAssertEqual(r.attachments.first?.contents(in: g), Data("hello".utf8))
            XCTAssertEqual(g.revisions.count, mode == .incremental ? 2 : 1)
            let k = try XCTUnwrap(PDFDocument(data: d))
            XCTAssertEqual(
                k.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "New title: even nicer, déjà vu")
            XCTAssertEqual(k.page(at: 1)?.label, "A-5")
            XCTAssertEqual(k.page(at: 1)?.rotation, 90)
            XCTAssertTrue(k.string?.contains("Test page 3") ?? false)
            if let s = run("/opt/homebrew/bin/pdfinfo", [u.path]) {
                XCTAssertTrue(s.contains("New title: even nicer, déjà vu"))
                XCTAssertFalse(s.contains("rror"), s)
            }
            // A rewrite must leave no trace of the old values
            if mode == .rewrite { XCTAssertNil(d.range(of: Data("Author Name".utf8))) }
            // Full removal
            var clean = r
            clean.removeAllMetadata()
            let c = try PDFFile(data: PDFSaver.save(file: g, original: r, edited: clean, mode: .rewrite))
            XCTAssertTrue(c.info.isEmpty)
            XCTAssertNil(c.catalog["Metadata"])
        }
    }

    func testXMP() throws {
        let src = """
            <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?><x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="uuid:1" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:CreatorTool="Word &amp; C" xmlns:foo="http://foo.example/"><foo:Bar rdf:parseType="Resource"><foo:a>1</foo:a><foo:b rdf:resource="http://x.y"/></foo:Bar></rdf:Description>
            <rdf:Description rdf:about="uuid:1" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:xmpMM="http://ns.adobe.com/xap/1.0/mm/" xmlns:stEvt="http://ns.adobe.com/xap/1.0/sType/ResourceEvent#"><dc:title><rdf:Alt><rdf:li xml:lang="x-default">Uno</rdf:li><rdf:li xml:lang="fr">Un</rdf:li></rdf:Alt></dc:title>
            <xmpMM:History><rdf:Seq><rdf:li stEvt:action="saved" stEvt:when="2020-01-01T10:00:00+01:00"/></rdf:Seq></xmpMM:History></rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end="w"?>
            """
        let p = try XMPPacket(data: Data(src.utf8))
        XCTAssertEqual(p.nodes.map(\.qualifiedName), ["xmp:CreatorTool", "foo:Bar", "dc:title", "xmpMM:History"])
        XCTAssertEqual(p.string(NS.dc, "title"), "Uno")
        XCTAssertEqual(p.string(NS.xmp, "CreatorTool"), "Word & C")
        let q = try XMPPacket(data: Data(p.xml().utf8))
        func strip(_ n: XMPNode) -> String {
            "\(n.ns)|\(n.name)|\(n.lang ?? "")|\(n.text ?? "")|\(n.children?.map(strip).joined(separator: ",") ?? "-")"
        }
        XCTAssertEqual(p.nodes.map(strip), q.nodes.map(strip))
        XCTAssertEqual(q.about, "uuid:1")
        XCTAssertThrowsError(try XMPPacket(data: Data("<a><b></a>".utf8)))
    }

    // MARK: Encryption

    func testEncryption() throws {
        for alg in EncryptionAlgorithm.allCases {
            let f = try PDFFile(data: Self.sample())
            let o = DocumentState(file: f)
            var e = o
            e.syncXMPFromInfo()
            e.encryption.mode = .set
            e.encryption.algorithm = alg
            e.encryption.userPassword = "user"
            e.encryption.ownerPassword = "owner"
            e.encryption.permissions = [.print, .copy]
            let d = try PDFSaver.save(file: f, original: o, edited: e)
            let u = write(d, "enc-\(alg).pdf")
            XCTAssertThrowsError(try PDFFile(data: d)) { XCTAssertEqual($0 as? PDFError, .passwordRequired) }
            for (pw, owner) in [("user", false), ("owner", true)] {
                let g = try PDFFile(data: d, password: pw)
                XCTAssertEqual(DocumentState(file: g).text(.title), "Café test")
                XCTAssertEqual(g.openedAsOwner, owner, "\(alg)")
                XCTAssertEqual(g.encryptionAlgorithm, alg)
            }
            let k = try XCTUnwrap(PDFDocument(data: d))
            XCTAssertTrue(k.unlock(withPassword: "user"), "\(alg)")
            XCTAssertTrue(k.string?.contains("Test page 2") ?? false, "\(alg)")
            if let s = run("/opt/homebrew/bin/pdfinfo", ["-upw", "user", u.path]) {
                XCTAssertTrue(s.contains("Café test"), s)
                XCTAssertTrue(s.contains("copy:yes change:no"), s)
            }

            // Append and rewrite while keeping protection, then remove it
            let g = try PDFFile(data: d, password: "owner")
            let go = DocumentState(file: g)
            for mode in [SaveMode.incremental, .rewrite] {
                var ge = go
                ge.set(.title, "Still encrypted")
                let d2 = try PDFSaver.save(file: g, original: go, edited: ge, mode: mode)
                let k2 = try XCTUnwrap(PDFDocument(data: d2))
                XCTAssertTrue(k2.unlock(withPassword: "user"), "\(alg) \(mode)")
                XCTAssertEqual(k2.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Still encrypted")
                XCTAssertTrue(k2.string?.contains("Test page 2") ?? false, "\(alg) \(mode)")
            }
            var ge = go
            ge.encryption.mode = .none
            let plain = try PDFFile(data: PDFSaver.save(file: g, original: go, edited: ge))
            XCTAssertFalse(plain.isEncrypted)
            XCTAssertEqual(DocumentState(file: plain).text(.title), "Café test")
        }
    }

    // MARK: Signatures

    func testSignAndVerify() async throws {
        var ec = Certificate.Request()
        ec.name = "EC Signer"
        ec.useEllipticCurve = true
        for (i, cred) in [Self.signer, try .create(ec, store: false)].enumerated() {
            for hash in HashAlgorithm.forSigning {
                var o = SigningOptions(credential: cred)
                o.hash = hash
                o.reason = "Approval ✓"
                o.location = "Rome"
                let d = try await Signatures.sign(Self.sample(), options: o)
                let s = try XCTUnwrap(Signatures.verify(PDFFile(data: d)).first)
                XCTAssertEqual(s.integrity, .valid)
                XCTAssertEqual(s.coverage, .wholeFile)
                XCTAssertEqual(s.trust, .selfSigned)
                XCTAssertEqual(s.reason, "Approval ✓")
                XCTAssertEqual(s.hash, hash)
                let u = write(d, "sign-\(i)-\(hash.rawValue).pdf")
                if let r = run("/opt/homebrew/bin/pdfsig", [u.path]) {
                    XCTAssertTrue(r.contains("Signature is Valid"), r)
                    XCTAssertTrue(r.contains("Total document signed"), r)
                }
                // A single altered byte
                var bad = d
                let at = bad.range(of: Data("/MediaBox".utf8))!.upperBound + 3
                bad[at] = bad[at] == 0x30 ? 0x31 : 0x30
                XCTAssertEqual(Signatures.verify(try PDFFile(data: bad)).first?.integrity, .modified)
            }
        }
    }

    func testVisibleMultipleAndEdits() async throws {
        let f0 = try PDFFile(data: Self.sample())
        let s0 = DocumentState(file: f0)
        var e0 = s0
        e0.pages[f0.pages[1].ref.num] = ["Rotate": .int(90)]
        var o = SigningOptions(credential: Self.signer)
        o.certification = .forms
        o.appearance = SignatureAppearance(
            page: 0, rect: CGRect(x: 300, y: 80, width: 220, height: 70), title: "Olivia Martin",
            lines: ["Digitally signed", "25/12/2026 18:52", "Reason: approval"])
        let one = try await Signatures.sign(PDFSaver.save(file: f0, original: s0, edited: e0), options: o)
        o.appearance?.page = 1
        o.appearance?.rect = CGRect(x: 60, y: 60, width: 70, height: 220)
        let two = try await Signatures.sign(one, options: o)
        let u = write(two, "visible.pdf")
        let f = try PDFFile(data: two)
        let v = Signatures.verify(f)
        XCTAssertEqual(v.count, 2)
        XCTAssertEqual(v[0].coverage, .revision(2))
        XCTAssertEqual(v[1].coverage, .wholeFile)
        XCTAssertEqual(v[0].certification, .forms)
        XCTAssertNil(v[1].certification)
        XCTAssertTrue(v.allSatisfy(\.isSound), "\(v[0].changesAfter)")
        if let r = run("/opt/homebrew/bin/pdfsig", [u.path]) {
            XCTAssertEqual(r.components(separatedBy: "Signature is Valid").count, 3, r)
        }
        for (i, p) in [0, 1].enumerated() {
            let img = PDFDocument(data: two)!.page(at: p)!.thumbnail(of: CGSize(width: 900, height: 900), for: .mediaBox)
            try NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(
                to: Self.out.appending(path: "visible-\(i).png"))
        }
        // Metadata edited after signing is appended and the signature stays valid
        let o1 = DocumentState(file: f)
        var e1 = o1
        e1.set(.title, "After signing")
        let three = try PDFFile(data: PDFSaver.save(file: f, original: o1, edited: e1))
        let v3 = Signatures.verify(three)
        XCTAssertTrue(v3.allSatisfy { $0.integrity == .valid && $0.isSound })
        XCTAssertEqual(v3[1].changesAfter.map(\.kind), [.metadata])
        // A content change is reported
        e1 = o1
        e1.pages[f.pages[0].ref.num] = ["Contents": .null]
        let v4 = Signatures.verify(try PDFFile(data: PDFSaver.save(file: f, original: o1, edited: e1, mode: .incremental)))
        XCTAssertFalse(v4[0].isSound)
        // A rewrite removes signatures cleanly
        let c = try PDFFile(data: PDFSaver.save(file: f, original: o1, edited: o1, mode: .rewrite))
        XCTAssertFalse(c.hasSignatures)
        XCTAssertNil(c.catalog["AcroForm"])
        XCTAssertNil(c.catalog["Perms"])
        XCTAssertEqual(try PDFFile(data: XCTUnwrap(f.data(ofRevision: 2))).revisions.count, 2)
    }

    func testSignEncrypted() async throws {
        let f = try PDFFile(data: Self.sample())
        let o = DocumentState(file: f)
        var e = o
        e.encryption.mode = .set
        e.encryption.ownerPassword = "x"
        let d = try await Signatures.sign(
            PDFSaver.save(file: f, original: o, edited: e), options: SigningOptions(credential: Self.signer))
        XCTAssertEqual(Signatures.verify(try PDFFile(data: d)).first?.integrity, .valid)
        let u = write(d, "sign-enc.pdf")
        if let r = run("/opt/homebrew/bin/pdfsig", [u.path]) { XCTAssertTrue(r.contains("Signature is Valid"), r) }
    }

    func testNetworkTimestamp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PDFCORE_NET"] != nil)
        var o = SigningOptions(credential: Self.signer)
        let t = TimestampServer(url: URL(string: "http://timestamp.digicert.com")!)
        o.timestamp = t
        let d = try await Signatures.timestamp(Signatures.sign(Self.sample(), options: o), server: t)
        let v = Signatures.verify(try PDFFile(data: d))
        XCTAssertEqual(v.count, 2)
        XCTAssertEqual(v[0].timestamp?.integrity, .valid)
        XCTAssertTrue(v[1].isTimestamp)
        XCTAssertEqual(v[1].integrity, .valid)
        print("TSA:", v[1].signerName, v[1].trust, v[1].timestamp!.date, "chain", v[1].chain.map(\.commonName))
        let l = try await Revocation.addLTV(d)
        print("LTV:", l.warnings)
        let w = Signatures.verify(try PDFFile(data: l.data))
        XCTAssertTrue(w.allSatisfy(\.isSound))
        print("ltv", w.map(\.hasLTV))
        let u = write(l.data, "ltv.pdf")
        print(run("/opt/homebrew/bin/pdfsig", [u.path]) ?? "")
    }

    func testP7M() async throws {
        let pdf = Self.sample()
        let d = try await P7M.sign(pdf, options: SigningOptions(credential: Self.signer))
        let p = try P7M(d)
        XCTAssertEqual(p.content, pdf)
        XCTAssertEqual(p.signers.first?.integrity, .valid)
        XCTAssertNotNil(p.signers.first?.date)
        let nested = try await P7M.sign(d, options: SigningOptions(credential: Self.signer))
        let q = try P7M(nested.base64EncodedData())
        XCTAssertEqual(q.content, pdf)
        XCTAssertEqual(q.signers.count, 2)
        let u = write(d, "envelope.pdf.p7m")
        let dst = Self.out.appending(path: "envelope-extracted.pdf")
        if let r = run(
            "/opt/homebrew/bin/openssl",
            [
                "cms", "-verify", "-inform", "DER", "-in", u.path, "-CAfile",
                write(Data(Self.signer.certificate.pem.utf8), "signer.pem").path, "-partial_chain", "-purpose", "any", "-cades",
                "-out", dst.path,
            ])
        {
            XCTAssertTrue(r.contains("successful"), r)
            XCTAssertEqual(try Data(contentsOf: dst), pdf)
        }
        XCTAssertThrowsError(try P7M(pdf))
    }

    /// Envelopes made by OpenSSL with algorithms and encodings different from ours.
    func testOpenSSLInterop() throws {
        let ssl = "/opt/homebrew/bin/openssl"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: ssl))
        let pdf = Self.sample()
        let src = write(pdf, "ossl.pdf")
        let dir = Self.out.path
        for (name, key, extra, alg) in [
            (
                "pss", ["-newkey", "rsa:2048"],
                ["-md", "sha512", "-keyopt", "rsa_padding_mode:pss", "-keyopt", "rsa_pss_saltlen:digest"], HashAlgorithm.sha512
            ),
            ("p384", ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-384"], ["-md", "sha384"], .sha384),
            ("ber", ["-newkey", "rsa:2048"], ["-md", "sha256", "-stream"], .sha256),
            ("noattr", ["-newkey", "rsa:2048"], ["-md", "sha256", "-noattr"], .sha256),
        ] {
            _ = run(
                ssl,
                [
                    "req", "-x509", "-nodes", "-days", "30", "-subj", "/C=IT/CN=OpenSSL \(name)", "-keyout", "\(dir)/\(name).key",
                    "-out", "\(dir)/\(name).pem",
                ] + key)
            let log = run(
                ssl,
                [
                    "cms", "-sign", "-binary", "-nodetach", "-outform", "DER", "-in", src.path, "-signer", "\(dir)/\(name).pem",
                    "-inkey", "\(dir)/\(name).key", "-out", "\(dir)/\(name).p7m",
                ] + extra)
            let d = try XCTUnwrap(FileManager.default.contents(atPath: "\(dir)/\(name).p7m"), log ?? "")
            let p = try P7M(d)
            XCTAssertEqual(p.content, pdf, name)
            XCTAssertEqual(p.signers.first?.integrity, .valid, name)
            XCTAssertEqual(p.signers.first?.algorithm, alg.rawValue)
            XCTAssertEqual(p.signers.first?.certificate?.commonName, "OpenSSL \(name)")
            var bad = d
            let at = d.range(of: Data("/MediaBox".utf8))!.lowerBound
            bad[at + 1] = 0x4E
            XCTAssertEqual(try P7M(bad).signers.first?.integrity, .modified, name)
        }
    }

    func testNetworkEUTrust() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PDFCORE_NET"] != nil)
        let list = try await EUTrustList.shared.services("IT")
        print("Italy:", list.count, Set(list.map(\.provider)).sorted().prefix(6))
        XCTAssertGreaterThan(list.count, 20)
        let one = try await EUTrustList.shared.provider(for: [list[0].cert])
        XCTAssertNotNil(one)
        let none = try await EUTrustList.shared.provider(for: [Self.signer.certificate])
        XCTAssertNil(none)
    }

    func testFileAttributes() throws {
        let u = write(Self.sample(), "attributes.pdf")
        let o = FileAttributes(url: u)
        var e = o
        e.creation = Date(timeIntervalSince1970: 1_000_000_000)
        e.modification = Date(timeIntervalSince1970: 1_100_000_000)
        e.lastOpened = Date(timeIntervalSince1970: 1_200_000_000)
        e.tags = ["Work", "Red"]
        e.comment = "nöte"
        e.whereFroms = ["https://example.com/a.pdf"]
        e.isLocked = true
        try e.apply(from: o, to: u)
        let r = FileAttributes(url: u)
        XCTAssertEqual(r.creation, e.creation)
        XCTAssertEqual(r.modification, e.modification)
        XCTAssertEqual(r.lastOpened, e.lastOpened)
        XCTAssertEqual(r.tags, e.tags)
        XCTAssertEqual(r.comment, e.comment)
        XCTAssertEqual(r.whereFroms, e.whereFroms)
        XCTAssertTrue(r.isLocked)
        var f = r
        f.isLocked = false
        f.comment = ""
        try f.apply(from: r, to: u)
        try FileAttributes.replace(u, with: Self.sample(pages: 1))
        let s = FileAttributes(url: u)
        XCTAssertEqual(s.creation, e.creation)
        XCTAssertEqual(s.tags, e.tags)
        XCTAssertEqual(s.comment, "")
    }

    // MARK: Robustness

    func testRepair() throws {
        let d = Self.sample()
        var broken = d
        broken.replaceSubrange(d.range(of: Data("startxref".utf8), options: .backwards)!, with: Data("startxxxx".utf8))
        for x in [broken, Data(d.prefix(d.count - 200)), Data("garbage\n".utf8) + d] {
            let f = try PDFFile(data: x)
            XCTAssertEqual(f.pages.count, 3)
            let o = DocumentState(file: f)
            var e = o
            e.set(.title, "Repaired")
            for m in [SaveMode.incremental, .rewrite] {
                let s = try PDFSaver.save(file: f, original: o, edited: e, mode: m)
                XCTAssertEqual(DocumentState(file: try PDFFile(data: s)).text(.title), "Repaired")
                XCTAssertEqual(PDFDocument(data: s)?.pageCount, 3)
            }
        }
        XCTAssertThrowsError(try PDFFile(data: Data("not a pdf".utf8)))
        XCTAssertThrowsError(try PDFFile(data: Data()))
        // Random input must never crash
        var g = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            var x = d
            for _ in 0..<40 { x[Int.random(in: 0..<x.count, using: &g)] = UInt8.random(in: 0...255, using: &g) }
            if let f = try? PDFFile(data: x) {
                let o = DocumentState(file: f)
                _ = DocumentScanner.scan(f)
                _ = try? PDFSaver.save(file: f, original: o, edited: o, mode: .rewrite)
            }
        }
    }

    /// PDF keywords must never go through localization.
    func testScanFindsFonts() throws {
        let report = DocumentScanner.scan(try PDFFile(data: Self.sample()))
        XCTAssertFalse(report.fonts.isEmpty)
        XCTAssertTrue(report.fonts.allSatisfy(\.embedded))
        XCTAssertTrue(Attachment.relationships.contains("Data"))
        XCTAssertEqual(InfoEntry(key: "SomeDate", object: .text("2024-01-02")).kind, .date)
    }

    /// Real PDFs listed in PDFCORE_CORPUS: a rewrite must keep pages and text.
    func testCorpus() throws {
        guard let list = ProcessInfo.processInfo.environment["PDFCORE_CORPUS"] else { throw XCTSkip("no corpus") }
        var n = 0
        var t = 0.0
        for p in try String(contentsOfFile: list, encoding: .utf8).split(separator: "\n").map(String.init) {
            guard let d = FileManager.default.contents(atPath: p), let k = PDFDocument(data: d), !k.isLocked else { continue }
            let c = ContinuousClock()
            let s = c.now
            let f: PDFFile
            do { f = try PDFFile(data: d) } catch {
                XCTFail("\(p): \(error)")
                continue
            }
            var o = DocumentState(file: f)
            t += Double((c.now - s).components.attoseconds) / 1e18
            _ = Signatures.verify(f)
            _ = DocumentScanner.scan(f)
            XCTAssertEqual(f.pages.count, k.pageCount, p)
            let base = o
            o.set(.title, "Corpus")
            for m in [SaveMode.rewrite, .incremental] {
                let out = try PDFSaver.save(file: f, original: base, edited: o, mode: m)
                guard let q = PDFDocument(data: out) else {
                    XCTFail("\(p) \(m): did not reopen")
                    continue
                }
                XCTAssertEqual(q.pageCount, k.pageCount, p)
                XCTAssertEqual(q.string, k.string, "\(p) \(m)")
                XCTAssertEqual(DocumentState(file: try PDFFile(data: out)).text(.title), "Corpus", p)
            }
            var all = base
            all.cleanup = Set(CleanupItem.allCases)
            let cl = try PDFSaver.save(file: f, original: base, edited: all)
            XCTAssertEqual(PDFDocument(data: cl)?.string, k.string, p + " cleaned")
            let rep = DocumentScanner.scan(try PDFFile(data: cl))
            XCTAssertEqual(rep.cleanup, [:], p)
            n += 1
        }
        print("corpus: \(n) files, average open time \(t / Double(max(n, 1)) * 1000) ms")
    }
}
