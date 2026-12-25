import PDFCore
import SwiftUI

struct FileView: View {
    var model: DocumentModel
    @State private var name = ""
    @State private var newSource = ""

    var body: some View {
        let f = model.state.file
        Form {
            Section("Identity") {
                LabeledContent("Name") {
                    TextField("", text: $name).labelsHidden().multilineTextAlignment(.trailing).onSubmit {
                        model.rename(name)
                        name = model.url.lastPathComponent
                    }
                }
                LabeledContent("Folder") {
                    HStack {
                        Text((model.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath).truncationMode(
                            .middle
                        ).lineLimit(1).textSelection(.enabled)
                        Button("Show", systemImage: "arrow.right.circle") {
                            NSWorkspace.shared.activateFileViewerSelecting([model.url])
                        }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                LabeledContent("Size", value: L("\(f.size.bytes) (\(f.size.formatted()) bytes)"))
                LabeledContent("Owner", value: "\(f.owner) · \(String(f.permissions, radix: 8))")
            }
            Section("Finder") {
                LabeledContent("Tags") {
                    TokenField(placeholder: L("Add tag"), tokens: model.binding(L("Tags"), \.file.tags)).frame(
                        maxWidth: .infinity, alignment: .trailing)
                }
                TextField(
                    "Spotlight comment", text: model.binding(L("Comment"), \.file.comment), prompt: Text("No comment"),
                    axis: .vertical
                ).lineLimit(1...4)
                Toggle("Locked", isOn: model.binding(L("File Lock"), \.file.isLocked))
                Toggle("Hide extension", isOn: model.binding(L("File Extension"), \.file.hidesExtension))
            }
            Section {
                ForEach(Array(f.whereFroms.enumerated()), id: \.offset) { i, u in
                    HStack {
                        Text(u).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                        Spacer()
                        Button("Remove", systemImage: "minus.circle", role: .destructive) {
                            model.edit(L("Where From")) {
                                if $0.file.whereFroms.indices.contains(i) { $0.file.whereFroms.remove(at: i) }
                            }
                        }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                TextField("Add address", text: $newSource, prompt: Text("https://…")).onSubmit {
                    let s = newSource
                    if !s.isEmpty { model.edit(L("Where From")) { $0.file.whereFroms.append(s) } }
                    newSource = ""
                }
                if let q = f.quarantine {
                    LabeledContent {
                        Button("Remove", role: .destructive) { model.edit(L("Quarantine")) { $0.file.quarantine = nil } }
                    } label: {
                        Text("Quarantine")
                        Text(quarantine(q))
                    }
                }
            } header: {
                Text("Where From")
            } footer: {
                Text("macOS remembers where you downloaded a file from and shows it to anyone who receives it.").font(.callout)
                    .foregroundStyle(.secondary)
            }
            if !f.extended.isEmpty {
                Section("Extended Attributes") {
                    ForEach(f.extended.keys.sorted(), id: \.self) { k in
                        LabeledContent {
                            Text(f.extended[k]!.count.bytes).foregroundStyle(.secondary)
                            Button("Remove", systemImage: "minus.circle", role: .destructive) {
                                model.edit(L("Attribute")) { $0.file.extended[k] = nil }
                            }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        } label: {
                            Text(k).font(.callout.monospaced())
                        }
                    }
                }
            }
            Section("Checksums") {
                if let h = model.hashes {
                    ForEach(h, id: \.name) { x in LabeledContent(x.name) { CopyableValue(value: x.value) } }
                } else {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Computing…").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .paneForm()
        .onAppear { name = model.url.lastPathComponent }
    }

    private func quarantine(_ q: String) -> String {
        let p = q.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        let d =
            p.count > 1
            ? Int(p[1], radix: 16).map { Date(timeIntervalSince1970: Double($0)).formatted(date: .abbreviated, time: .shortened) }
            : nil
        return [p.count > 2 ? p[2].nonEmptyOr(L("Unknown app")) : nil, d].compactMap { $0 }.joined(separator: " · ")
    }
}
