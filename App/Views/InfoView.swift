import PDFCore
import SwiftUI

struct InfoView: View {
    var model: DocumentModel

    var body: some View {
        Form {
            Section {
                field(.title, L("Document title"), big: true)
                field(.author, L("Name. Separate several authors with “;”"))
                field(.subject, L("What it is about"), lines: 1...6)
                LabeledContent {
                    HStack(alignment: .top) {
                        TokenField(placeholder: L("Add keyword"), tokens: keywords).frame(
                            maxWidth: .infinity, alignment: .leading)
                        ConflictBadge(model: model, field: .keywords)
                    }
                } label: {
                    Text("Keywords")
                }
            } footer: {
                Text(
                    model.doc.xmp == nil
                        ? "This document only has an Info dictionary." : "Every edit updates Info and XMP together."
                ).font(.callout).foregroundStyle(.secondary)
            }
            Section("Origin") {
                field(.creator, L("App that created the original"))
                field(.producer, L("Library that generated the PDF"))
                LabeledContent("Trapping") {
                    HStack {
                        Picker("", selection: model.text(.trapped)) {
                            Text("Not set").tag("")
                            Text("Yes").tag("True")
                            Text("No").tag("False")
                            Text("Unknown").tag("Unknown")
                        }.labelsHidden().fixedSize()
                        ConflictBadge(model: model, field: .trapped)
                    }
                }
            }
            custom
            if model.doc.xmp == nil, model.doc.xmpBroken == nil {
                Section {
                    LabeledContent {
                        Button("Create XMP") { model.editDoc(L("Create XMP")) { $0.syncXMPFromInfo() } }.buttonStyle(.glass)
                    } label: {
                        Text("No modern metadata")
                        Text("XMP is the standard read by Adobe apps and document archives.")
                    }
                }
            }
        }
        .paneForm()
        .toolbar { MetadataMenu(model: model) }
    }

    private var keywords: Binding<[String]> {
        let s = model.doc.text(.keywords)
        return Binding {
            s.split(whereSeparator: { ",;".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        } set: { v in
            model.editDoc(L("Keywords")) {
                $0.set(.keywords, v.joined(separator: s.contains(";") || !s.contains(",") ? "; " : ", "))
            }
        }
    }

    private func field(_ f: DocumentState.Field, _ prompt: String, big: Bool = false, lines: ClosedRange<Int> = 1...3)
        -> some View
    {
        HStack(alignment: .firstTextBaseline) {
            TextField(f.label, text: model.text(f), prompt: Text(prompt), axis: .vertical).lineLimit(lines).font(
                big ? .title3.weight(.semibold) : .body)
            ConflictBadge(model: model, field: f)
        }
    }

    private var custom: some View {
        Section {
            ForEach(model.doc.info.filter { !InfoEntry.standardKeys.contains($0.key) }) { e in
                CustomInfoRow(entry: e) { new in
                    model.editDoc(e.key.nonEmptyOr(L("Field")), key: "info\(e.id)") { s in
                        if let i = s.info.firstIndex(where: { $0.id == e.id }) { s.info[i] = new }
                    }
                } remove: {
                    model.editDoc(L("Remove Field")) { $0.info.removeAll { $0.id == e.id } }
                }
            }
            Button("Add Field", systemImage: "plus") {
                model.editDoc(L("New Field")) { s in
                    var n = "NewField"
                    var i = 2
                    while s.info.contains(where: { $0.key == n }) {
                        n = "NewField\(i)"
                        i += 1
                    }
                    s.info.append(InfoEntry(key: n, kind: .text, text: ""))
                }
            }
            .buttonStyle(.borderless)
        } header: {
            Text("Custom Fields")
        }
    }
}

private struct CustomInfoRow: View {
    var entry: InfoEntry
    var update: (InfoEntry) -> Void
    var remove: () -> Void
    private func bind<T>(_ p: WritableKeyPath<InfoEntry, T>) -> Binding<T> {
        Binding {
            entry[keyPath: p]
        } set: {
            var e = entry
            e[keyPath: p] = $0
            update(e)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            TextField("Key", text: bind(\.key)).labelsHidden().textFieldStyle(.plain).font(.body.weight(.medium)).frame(
                width: 150)
            Group {
                if entry.kind == .date, let d = PDFDate(entry.text) {
                    PreciseDatePicker(
                        date: Binding {
                            d.date
                        } set: {
                            var e = entry
                            e.text = PDFDate($0, offset: d.offset).pdfString
                            update(e)
                        }, timeZone: d.timeZone
                    ).fixedSize()
                    Spacer(minLength: 0)
                } else {
                    TextField("Value", text: bind(\.text), prompt: Text("Value"), axis: .vertical).labelsHidden().textFieldStyle(
                        .plain
                    ).lineLimit(1...5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !entry.isValid {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(
                    "This value is not valid for the chosen type and will not be saved")
            }
            Picker(
                "Type",
                selection: Binding {
                    entry.kind
                } set: { k in
                    var e = entry
                    e.kind = k
                    if k == .date, PDFDate(e.text) == nil { e.text = PDFDate.now().pdfString }
                    update(e)
                }
            ) { ForEach(InfoEntry.Kind.allCases) { Text($0.label).tag($0) } }.labelsHidden().fixedSize()
            Button("Remove", systemImage: "minus.circle", role: .destructive, action: remove).labelStyle(.iconOnly).buttonStyle(
                .borderless)
        }
    }
}

/// Flags fields where Info and XMP disagree and lets the user pick a value.
struct ConflictBadge: View {
    var model: DocumentModel
    var field: DocumentState.Field
    @State private var open = false
    var body: some View {
        if model.doc.conflict(field) {
            Button("Different values", systemImage: "arrow.triangle.2.circlepath") { open = true }
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.orange).help(
                    "Info and XMP hold different values"
                )
                .popover(isPresented: $open) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Which value is right?").font(.headline)
                        choice("Info", show(model.doc.infoText(field.infoKey)))
                        choice("XMP", show(model.doc.xmpText(field)))
                    }
                    .padding().frame(width: 340, alignment: .leading)
                }
                .transition(.scale.combined(with: .opacity))
        }
    }
    private func show(_ s: String?) -> String {
        field.isDate ? s.flatMap(PDFDate.init)?.date.formatted(date: .long, time: .standard) ?? s ?? "" : s ?? ""
    }
    private func choice(_ source: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(source).font(.callout).foregroundStyle(.secondary)
                Text(value).lineLimit(4).textSelection(.enabled)
            }
            Spacer()
            Button("Use") {
                model.editDoc(field.label) { s in
                    if field.isDate {
                        s.set(
                            field, date: (source == "Info" ? s.infoText(field.infoKey) : s.xmpText(field)).flatMap(PDFDate.init))
                    } else {
                        s.set(field, (source == "Info" ? s.infoText(field.infoKey) : s.xmpText(field)) ?? "")
                    }
                }
                open = false
            }
            .buttonStyle(.glass)
        }
    }
}

struct MetadataMenu: ToolbarContent {
    var model: DocumentModel
    var body: some ToolbarContent {
        ToolbarItem(placement: .automatic) {
            Menu("Actions", systemImage: "ellipsis") {
                Button("Import from PDF or XMP…", systemImage: "square.and.arrow.down") { model.importMetadata() }
                Button("Export as JSON…", systemImage: "curlybraces") { model.exportJSON() }
                Button("Export XMP…", systemImage: "chevron.left.forwardslash.chevron.right") { model.exportXMP() }.disabled(
                    model.doc.xmp == nil)
                Divider()
                Button("Copy Info to XMP", systemImage: "arrow.right") {
                    model.editDoc(L("Copy Info to XMP")) { $0.syncXMPFromInfo() }
                }
                Button("Copy XMP to Info", systemImage: "arrow.left") {
                    model.editDoc(L("Copy XMP to Info")) { $0.syncInfoFromXMP() }
                }.disabled(model.doc.xmp == nil)
                Divider()
                Button("Remove All Metadata", systemImage: "trash", role: .destructive) {
                    model.editDoc(L("Remove Metadata")) { $0.removeAllMetadata() }
                }
            }
        }
    }
}
