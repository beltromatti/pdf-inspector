import PDFCore
import SwiftUI

struct HistoryView: View {
    var model: DocumentModel
    @State private var changes: [Int: [RevisionChange]] = [:]

    var body: some View {
        let revs = (model.file?.revisions ?? []).reversed().map { $0 }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if revs.count <= 1 {
                    Text("The file holds a single version. No past changes can be recovered.").foregroundStyle(.secondary)
                        .padding(.bottom, 20)
                }
                ForEach(revs) { r in
                    HStack(alignment: .top, spacing: 16) {
                        VStack(spacing: 0) {
                            Image(systemName: r.number == revs.count ? "largecircle.fill.circle" : "circle.fill").font(
                                r.number == revs.count ? .title3 : .caption
                            ).foregroundStyle(.tint).frame(width: 24, height: 24)
                            if r.number > 1 { Rectangle().fill(.tint.opacity(0.3)).frame(width: 2).frame(maxHeight: .infinity) }
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(r.number == 1 ? "Original version" : "Revision \(r.number)").font(.headline)
                                if r.number == revs.count { Chip(text: L("Current"), icon: "checkmark", tint: .accentColor) }
                                Spacer()
                                Text(r.size.bytes).foregroundStyle(.secondary)
                                Button("Extract…") { extract(r.number) }.buttonStyle(.glass).controlSize(.small)
                            }
                            if let s = model.signatures?.first(where: {
                                $0.coverage == .revision(r.number) || ($0.coverage == .wholeFile && r.number == revs.count)
                            }) {
                                Label(
                                    s.isTimestamp ? "Sealed by a timestamp" : "Signed by \(s.signerName)",
                                    systemImage: "signature"
                                ).foregroundStyle(.green)
                            }
                            if let c = changes[r.number], !c.isEmpty {
                                FlowLayout {
                                    ForEach(c) {
                                        Chip(text: $0.label, icon: icon($0.kind), tint: $0.affectsContent ? .orange : .secondary)
                                    }
                                }
                            } else {
                                Text(
                                    r.number == 1
                                        ? "\(r.changedObjects.count) objects"
                                        : changes[r.number] == nil ? "Analyzing…" : "No relevant differences"
                                ).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.bottom, 26)
                    }
                }
            }
            .padding(28).frame(maxWidth: 780, alignment: .leading).frame(maxWidth: .infinity)
        }
        .task {
            guard let f = model.file else { return }
            for r in f.revisions.reversed() where r.number > 1 {
                let c = await Task.detached { Signatures.changes(in: f, revision: r.number) }.value
                if Task.isCancelled { return }
                withAnimation(.smooth) { changes[r.number] = c }
            }
        }
    }

    private func icon(_ k: RevisionChange.Kind) -> String {
        switch k {
        case .metadata: "text.page"
        case .signature: "signature"
        case .annotation: "text.bubble"
        case .form: "rectangle.and.pencil.and.ellipsis"
        case .validation: "checkmark.shield"
        case .structure: "gearshape"
        case .content: "doc.richtext"
        }
    }
    private func extract(_ n: Int) {
        guard let d = model.file?.data(ofRevision: n),
            let u = Panels.save(
                name: model.url.deletingPathExtension().lastPathComponent + "-rev\(n).pdf", in: model.url, type: .pdf)
        else { return }
        do { try d.write(to: u) } catch { model.fail(L("Extraction Failed"), error) }
    }
}
