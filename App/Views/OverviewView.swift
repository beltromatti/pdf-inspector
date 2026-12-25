import PDFCore
import SwiftUI

struct Insight: Identifiable {
    var icon: String, tint: Color, title: String, detail: String, action: String
    var run: () -> Void
    var id: String { title }
}

struct OverviewView: View {
    var model: DocumentModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                hero
                VStack(alignment: .leading, spacing: 26) {
                    if !insights.isEmpty { suggestions }
                    facts
                    if let f = model.scan?.fonts, !f.isEmpty { fonts(f) }
                }
                .padding(.horizontal, 28).frame(maxWidth: 980).frame(maxWidth: .infinity)
            }
            .padding(.bottom, 28)
        }
        .ignoresSafeArea(edges: .top)
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    // MARK: Header

    private var hero: some View {
        HStack(alignment: .bottom, spacing: 26) {
            Group {
                if let t = model.thumbnail {
                    Image(nsImage: t).resizable().aspectRatio(contentMode: .fit).frame(
                        width: min(280, 210 * t.size.width / max(1, t.size.height)),
                        height: min(210, 280 * t.size.height / max(1, t.size.width)))
                } else {
                    RoundedRectangle(cornerRadius: 6).fill(.quaternary).frame(width: 148, height: 210)
                }
            }
            .clipShape(.rect(cornerRadius: 6)).shadow(color: .black.opacity(0.28), radius: 18, y: 10)
            VStack(alignment: .leading, spacing: 10) {
                Text(model.doc.text(.title).nonEmptyOr(model.url.deletingPathExtension().lastPathComponent)).font(
                    .largeTitle.bold()
                ).lineLimit(3).minimumScaleFactor(0.6).textSelection(.enabled)
                Text(model.doc.text(.author).nonEmptyOr(L("No author set"))).font(.title3).foregroundStyle(.secondary).lineLimit(
                    2)
                FlowLayout(spacing: 7) { ForEach(chips, id: \.0) { Chip(text: $0.0, icon: $0.1, tint: $0.2) } }.padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 28).padding(.top, 76).padding(.bottom, 26)
        .frame(maxWidth: 980).frame(maxWidth: .infinity)
        .background {
            GeometryReader { g in
                if let t = model.thumbnail {
                    Image(nsImage: t).resizable().scaledToFill().frame(width: g.size.width, height: g.size.height).clipped()
                        .blur(radius: 60, opaque: true).saturation(1.6).opacity(0.35)
                        .mask(LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom))
                }
            }
            .backgroundExtensionEffect()
        }
    }

    private var chips: [(String, String, Color)] {
        var c: [(String, String, Color)] = [
            ("PDF \(model.doc.version)", "doc", .secondary), (model.state.file.size.bytes, "internaldrive", .secondary),
        ]
        if let x = model.doc.xmp, let p = x.string(NS.pdfaid, "part") {
            c.append(("PDF/A-\(p)\((x.string(NS.pdfaid, "conformance") ?? "").lowercased())", "archivebox", .blue))
        }
        if let p = model.doc.xmp?.string(NS.pdfuaid, "part") { c.append(("PDF/UA-\(p)", "accessibility", .blue)) }
        if let s = model.signatures, !s.isEmpty {
            let ok = s.allSatisfy(\.isSound)
            c.append(
                (
                    s.count == 1 ? L("Signed") : L("\(s.count) signatures"), ok ? "checkmark.seal.fill" : "xmark.seal.fill",
                    ok ? .green : .red
                ))
        }
        if let e = model.envelope {
            c.append(
                (
                    L("P7M envelope"), "envelope.badge.shield.half.filled",
                    e.signers.allSatisfy { $0.integrity == .valid } ? .green : .red
                ))
        }
        if model.file?.isEncrypted == true {
            c.append((model.file?.encryptionAlgorithm?.label ?? L("Encrypted"), "lock.fill", .orange))
        }
        if model.file?.isLinearized == true { c.append((L("Optimized for web"), "bolt", .secondary)) }
        if model.scan?.isTagged == true { c.append((L("Accessible"), "accessibility", .secondary)) }
        return c
    }

    // MARK: Insights

    private var insights: [Insight] {
        var out: [Insight] = []
        let d = model.doc
        func go(_ p: Pane) -> () -> Void { { model.pane = p } }
        if model.file?.wasRepaired == true {
            out.append(
                Insight(
                    icon: "bandage", tint: .orange, title: L("Damaged file, recovered"),
                    detail: L("The internal index was broken. Save a copy to get a healthy file."), action: L("Repair"),
                    run: { model.saveAs() }))
        }
        if let bad = model.signatures?.first(where: { !$0.isSound }) {
            out.append(
                Insight(
                    icon: "xmark.seal", tint: .red, title: L("A signature is not valid"),
                    detail: L("The signature by \(bad.signerName) no longer matches the content."), action: L("Inspect"),
                    run: go(.signatures)))
        }
        let c = d.conflicts
        if !c.isEmpty {
            out.append(
                Insight(
                    icon: "arrow.triangle.2.circlepath", tint: .orange, title: L("Metadata disagrees"),
                    detail: c.map(\.label).joined(separator: ", ") + L(": Info and XMP hold different values."),
                    action: L("Align"), run: { model.editDoc(L("Align Metadata")) { $0.syncXMPFromInfo() } }))
        }
        if d.xmpBroken != nil {
            out.append(
                Insight(
                    icon: "exclamationmark.triangle", tint: .orange, title: L("Unreadable XMP"),
                    detail: L("The packet contains invalid XML."), action: L("Fix"), run: go(.xmp)))
        }
        if d.text(.title).isEmpty {
            out.append(
                Insight(
                    icon: "textformat", tint: .blue, title: L("No title"), detail: L("You can start from the file name."),
                    action: L("Use Name"),
                    run: {
                        let t = model.url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
                        model.editDoc(L("Title")) { $0.set(.title, t) }
                    }))
        }
        if let s = model.scan {
            if let n = s.cleanup[.javascript] {
                out.append(
                    Insight(
                        icon: "curlybraces", tint: .red, title: L("Contains JavaScript"),
                        detail: n == 1 ? L("A PDF reader may run one script.") : L("A PDF reader may run \(n) scripts."),
                        action: L("View"), run: go(.privacy)))
            }
            if let n = s.cleanup[.imageExif] {
                out.append(
                    Insight(
                        icon: "camera.metering.unknown", tint: .purple, title: L("Photos with hidden data"),
                        detail: L("\(n) images keep EXIF data, possibly including location."), action: L("Clean"),
                        run: go(.privacy)))
            }
            if s.launchActions > 0 {
                out.append(
                    Insight(
                        icon: "exclamationmark.shield", tint: .red, title: L("Tries to launch programs"),
                        detail: L("The document contains actions that open files or apps."), action: L("Inspect"),
                        run: go(.structure)))
            }
            let missing = s.fonts.filter { !$0.embedded }
            if !missing.isEmpty {
                out.append(
                    Insight(
                        icon: "character.cursor.ibeam", tint: .orange, title: L("Fonts not embedded"),
                        detail: missing.prefix(3).map(\.name).joined(separator: ", ")
                            + (missing.count > 3 ? L(" and \(missing.count - 3) more") : ""), action: "", run: {}))
            }
        }
        if let a = model.file?.encryptionAlgorithm, a.isWeak {
            out.append(
                Insight(
                    icon: "lock.trianglebadge.exclamationmark", tint: .orange, title: L("Outdated encryption"),
                    detail: L("\(a.label) is easy to break."), action: L("Strengthen"), run: go(.security)))
        }
        if !model.isSigned, let r = model.file?.revisions.count, r > 1 {
            out.append(
                Insight(
                    icon: "clock.arrow.circlepath", tint: .blue, title: L("Previous versions are recoverable"),
                    detail: r == 2
                        ? L("The file still holds a past revision.") : L("The file still holds \(r - 1) past revisions."),
                    action: L("View"), run: go(.history)))
        }
        return out
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Worth Knowing").font(.title3.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                ForEach(insights) { i in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: i.icon).font(.title2).foregroundStyle(i.tint).frame(width: 30)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(i.title).fontWeight(.semibold)
                            Text(i.detail).font(.callout).foregroundStyle(.secondary).lineLimit(3).fixedSize(
                                horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        if !i.action.isEmpty { Button(i.action, action: i.run).buttonStyle(.glass).controlSize(.small) }
                    }
                    .padding(14).frame(maxWidth: .infinity, minHeight: 76, maxHeight: .infinity, alignment: .topLeading)
                    .background(.background.secondary, in: .rect(cornerRadius: 16))
                    .transition(.blurReplace)
                }
            }
        }
        .animation(.smooth, value: insights.map(\.id))
    }

    // MARK: Facts

    private var facts: some View {
        let s = model.scan
        let d = model.doc
        let p = model.file?.pages.first?.dict["MediaBox"]?.arrayValue?.compactMap(\.doubleValue) ?? []
        let mm: (Double) -> String = { ($0 / 72 * 25.4).formatted(.number.precision(.fractionLength(0))) }
        var rows: [(String, String, Pane)] = [
            (L("Created"), d.date(.created)?.date.formatted(date: .long, time: .shortened) ?? L("Not set"), .dates),
            (L("Modified"), d.date(.modified)?.date.formatted(date: .long, time: .shortened) ?? L("Not set"), .dates),
            (L("Application"), d.text(.creator).nonEmptyOr(L("Not set")), .info),
            (L("PDF producer"), d.text(.producer).nonEmptyOr(L("Not set")), .info),
            (
                L("Pages"),
                "\(model.pageCount)" + (p.count == 4 ? " · \(mm(abs(p[2] - p[0]))) × \(mm(abs(p[3] - p[1]))) mm" : ""), .pages
            ),
            (
                L("Language"),
                d.catalog["Lang"]?.textValue.map { Locale.current.localizedString(forIdentifier: $0) ?? $0 } ?? L("Not set"),
                .display
            ),
        ]
        if let s {
            rows.append((L("Internal objects"), s.objectCount.formatted(), .structure))
            rows.append((L("Images"), s.images.formatted(), .structure))
            if s.outlineItems > 0 { rows.append((L("Bookmarks"), s.outlineItems.formatted(), .display)) }
            if s.formFields > 0 {
                rows.append((L("Form fields"), s.formFields.formatted() + (s.hasXFA ? " (XFA)" : ""), .structure))
            }
            if s.links > 0 { rows.append((L("Web links"), s.links.formatted(), .structure)) }
            let notes = s.annotations.filter { !["Link", "Widget", "Popup"].contains($0.key) }.values.reduce(0, +)
            if notes > 0 {
                rows.append(
                    (
                        L("Comments"),
                        "\(notes)" + (s.commentAuthors.isEmpty ? "" : " · " + s.commentAuthors.sorted().joined(separator: ", ")),
                        .privacy
                    ))
            }
            if !s.layers.isEmpty { rows.append((L("Layers"), s.layers.joined(separator: ", "), .structure)) }
            if !s.outputIntents.isEmpty { rows.append((L("Color profile"), s.outputIntents.joined(separator: ", "), .structure)) }
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text("At a Glance").font(.title3.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 12)], spacing: 12) {
                ForEach(rows, id: \.0) { r in
                    Button {
                        model.pane = r.2
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(r.0).font(.callout).foregroundStyle(.secondary)
                            Text(r.1).fontWeight(.medium).lineLimit(2).multilineTextAlignment(.leading)
                        }
                        .padding(14).frame(maxWidth: .infinity, minHeight: 66, alignment: .topLeading)
                        .background(.background.secondary, in: .rect(cornerRadius: 16)).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func fonts(_ f: [PDFCore.FontInfo]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Fonts").font(.title3.bold())
            FlowLayout(spacing: 8) {
                ForEach(f) { x in
                    HStack(spacing: 6) {
                        Text(x.name)
                        Text(x.type).foregroundStyle(.secondary)
                        if !x.embedded {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help("Not embedded")
                        }
                    }
                    .font(.callout).padding(.horizontal, 11).padding(.vertical, 6).background(.background.secondary, in: .capsule)
                }
            }
        }
    }
}
