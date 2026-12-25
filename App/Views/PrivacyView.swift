import PDFCore
import SwiftUI

struct PrivacyView: View {
    var model: DocumentModel

    var body: some View {
        let d = model.doc
        let f = model.state.file
        let s = model.scan
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: "hand.raised.fill").font(.largeTitle).foregroundStyle(.tint).frame(width: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Before You Share").font(.headline)
                        Text("Choose what to strip. The pages keep looking the same.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Select All", action: all).buttonStyle(.glassProminent)
                }
            }
            Section("Who and When") {
                instant(L("Title, author and other Info fields"), L("\(d.info.count) fields"), d.info.isEmpty) {
                    $0.doc.info = []
                }
                instant(L("XMP packet"), L("\(d.xmp?.nodes.count ?? 0) properties"), d.xmp == nil && d.xmpBroken == nil) {
                    $0.doc.xmp = nil
                    $0.doc.xmpBroken = nil
                }
                instant(
                    L("Download address and quarantine"), f.whereFroms.first ?? L("Present"),
                    f.whereFroms.isEmpty && f.quarantine == nil
                ) {
                    $0.file.whereFroms = []
                    $0.file.quarantine = nil
                }
                instant(
                    L("Finder tags and comment"), (f.tags + [f.comment]).filter { !$0.isEmpty }.joined(separator: ", "),
                    f.tags.isEmpty && f.comment.isEmpty
                ) {
                    $0.file.tags = []
                    $0.file.comment = ""
                }
            }
            Section("Hidden in the Document") {
                if let s {
                    ForEach(CleanupItem.allCases.sorted { (s.cleanup[$0] ?? 0 > 0 ? 0 : 1) < (s.cleanup[$1] ?? 0 > 0 ? 0 : 1) }) {
                        c in
                        let n = s.cleanup[c] ?? 0
                        Toggle(
                            isOn: Binding {
                                d.cleanup.contains(c)
                            } set: { v in
                                model.editDoc(c.label) { if v { $0.cleanup.insert(c) } else { $0.cleanup.remove(c) } }
                            }
                        ) {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(c.label)
                                    Text(c.detail).font(.callout).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(n > 0 ? n.formatted() : L("None")).foregroundStyle(
                                    n > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary)
                                ).monospacedDigit()
                            }
                        }
                        .disabled(n == 0)
                    }
                } else {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Analyzing…").foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                LabeledContent {
                    Text(model.effectiveMode == .rewrite ? "Erased on save" : "Kept").foregroundStyle(
                        model.effectiveMode == .rewrite ? .green : .orange)
                } label: {
                    Text("Previous versions")
                    Text(
                        model.file.map { $0.revisions.count > 1 ? "\($0.revisions.count - 1) recoverable from the file" : "None" }
                            ?? "")
                }
            } footer: {
                if model.isSigned {
                    Text("This document is signed. Any internal cleanup removes the signatures.").font(.callout).foregroundStyle(
                        .orange)
                }
            }
        }
        .paneForm()
    }

    private func instant(_ t: String, _ detail: String, _ gone: Bool, _ body: @escaping (inout EditState) -> Void) -> some View {
        LabeledContent {
            if gone {
                Label("Already Clean", systemImage: "checkmark").foregroundStyle(.green).transition(.blurReplace)
            } else {
                Button("Remove") { withAnimation(.smooth) { model.edit(L("Remove \(t.lowercased())"), body) } }.buttonStyle(
                    .glass)
            }
        } label: {
            Text(t)
            Text(gone ? L("Nothing to remove") : detail).lineLimit(1)
        }
    }

    private func all() {
        let found = CleanupItem.allCases.filter { model.scan?.cleanup[$0] ?? 0 > 0 }
        withAnimation(.smooth) {
            model.edit(L("Full Cleanup")) { s in
                s.doc.removeAllMetadata()
                s.doc.cleanup.formUnion(found)
                s.file.whereFroms = []
                s.file.quarantine = nil
                s.file.tags = []
                s.file.comment = ""
            }
        }
    }
}
