import PDFCore
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

extension DocumentModel {
    func attach(_ urls: [URL]) {
        var new: [Attachment] = []
        for u in urls {
            guard let d = try? Data(contentsOf: u) else { continue }
            let v = try? u.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .contentTypeKey])
            new.append(
                Attachment(
                    name: u.lastPathComponent, data: d, mime: v?.contentType?.preferredMIMEType ?? "application/octet-stream",
                    creation: v?.creationDate.map(PDFDate.local), modified: v?.contentModificationDate.map(PDFDate.local)))
        }
        guard !new.isEmpty else { return }
        withAnimation(.snappy) {
            editDoc(new.count == 1 ? L("Attach \(new[0].name)") : L("Attach \(new.count) files")) { $0.attachments += new }
        }
    }
}

struct AttachmentsView: View {
    var model: DocumentModel
    @State private var quickLook: URL?

    var body: some View {
        let notes = model.scan?.annotationAttachments ?? []
        Group {
            if model.doc.attachments.isEmpty, notes.isEmpty {
                ContentUnavailableView {
                    Label("No Attachments", systemImage: "paperclip")
                } description: {
                    Text("Drop any file here to embed it in the PDF.")
                } actions: {
                    Button("Choose Files…", action: add).buttonStyle(.glassProminent)
                }
            } else {
                Form {
                    ForEach(model.doc.attachments) { a in
                        Section {
                            header(a) { model.editDoc(L("Remove \(a.name)")) { $0.attachments.removeAll { $0.id == a.id } } }
                            TextField("Name", text: model.item(L("Attachment Name"), \.attachments, a, \.name))
                            TextField(
                                "Description", text: model.item(L("Attachment Description"), \.attachments, a, \.desc),
                                prompt: Text("Optional"), axis: .vertical)
                            TextField("MIME type", text: model.item(L("Attachment Type"), \.attachments, a, \.mime))
                            Picker(
                                "Relationship",
                                selection: model.item(L("Attachment Relationship"), \.attachments, a, \.relationship)
                            ) { ForEach(Attachment.relationships, id: \.self) { Text(Attachment.relationshipLabel($0)).tag($0) } }
                            DateRow(title: L("Created"), date: model.item(L("Attachment Date"), \.attachments, a, \.creation))
                            DateRow(title: L("Modified"), date: model.item(L("Attachment Date"), \.attachments, a, \.modified))
                        }
                    }
                    if !notes.isEmpty { Section("In Comments") { ForEach(notes) { a in header(a, remove: nil) } } }
                }
                .paneForm()
            }
        }
        .toolbar { ToolbarItem(placement: .automatic) { Button("Add Attachment", systemImage: "plus", action: add) } }
        .quickLookPreview($quickLook)
    }

    private func header(_ a: Attachment, remove: (() -> Void)?) -> some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: (a.name as NSString).pathExtension) ?? .data))
                .resizable().frame(width: 36, height: 36)
            VStack(alignment: .leading) {
                Text(a.name).fontWeight(.semibold)
                Text(a.size.bytes + (a.page.map { L(" · page \($0 + 1)") } ?? "")).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Preview", systemImage: "eye") { preview(a) }
            Button("Extract…", systemImage: "square.and.arrow.up") { extract(a) }
            if let remove { Button("Remove", systemImage: "trash", role: .destructive) { withAnimation(.snappy, remove) } }
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
    }

    private func add() { model.attach(Panels.open(types: [.item], message: L("Choose the files to attach"), multiple: true)) }
    private func safeName(_ a: Attachment) -> String {
        (a.name as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-").nonEmptyOr(L("attachment"))
    }
    private func extract(_ a: Attachment) {
        guard let f = model.file, let d = a.contents(in: f), let u = Panels.save(name: safeName(a), in: model.url, type: nil)
        else { return }
        do { try d.write(to: u) } catch { model.fail(L("Extraction Failed"), error) }
    }
    private func preview(_ a: Attachment) {
        guard let f = model.file, let d = a.contents(in: f) else { return }
        let dir = FileManager.default.temporaryDirectory.appending(path: a.id.uuidString)
        let u = dir.appending(path: safeName(a))
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if (try? d.write(to: u)) != nil { quickLook = u }
    }
}
