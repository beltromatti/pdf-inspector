import PDFCore
import SwiftUI

/// Every date in the document, wherever it lives, on a single page.
struct DatesView: View {
    var model: DocumentModel
    @State private var settingAll = false
    @State private var target = PDFDate.now()

    var body: some View {
        Form {
            Section {
                DateRow(title: L("Created"), date: model.date(.created), invalidText: bad(.created), others: others)
                DateRow(title: L("Last modified"), date: model.date(.modified), invalidText: bad(.modified), others: others)
            } header: {
                Text("Document")
            } footer: {
                if !model.doc.conflicts.filter(\.isDate).isEmpty {
                    HStack {
                        Text("Info and XMP hold different dates. Info values are shown here.")
                        ConflictBadge(model: model, field: .created)
                        ConflictBadge(model: model, field: .modified)
                    }.font(.callout).foregroundStyle(.orange)
                }
            }
            let nodes = xmpDates
            if !nodes.isEmpty {
                Section("XMP") { ForEach(nodes) { n in DateRow(title: n.label, subtitle: n.tag, date: xmp(n), others: others) } }
            }
            let extra = model.doc.info.filter { $0.kind == .date && !InfoEntry.standardKeys.contains($0.key) }
            if !extra.isEmpty {
                Section("Custom Fields") {
                    ForEach(extra) { e in
                        DateRow(
                            title: e.key,
                            date: Binding {
                                PDFDate(e.text)
                            } set: { v in
                                model.editDoc(e.key, key: "\(e.id)") { s in
                                    if let v, let i = s.info.firstIndex(where: { $0.id == e.id }) {
                                        s.info[i].text = v.pdfString
                                    } else {
                                        s.info.removeAll { $0.id == e.id }
                                    }
                                }
                            }, others: others)
                    }
                }
            }
            Section("File on Disk") {
                DateRow(
                    title: L("File created"), date: disk(L("File Creation Date"), \.creation), showsZone: false,
                    allowsRemoval: false, others: others)
                DateRow(
                    title: L("File modified"), date: disk(L("File Modification Date"), \.modification), showsZone: false,
                    allowsRemoval: false, others: others)
                DateRow(title: L("Last opened"), date: disk(L("Last opened"), \.lastOpened), showsZone: false, others: others)
                if let a = model.state.file.added {
                    LabeledContent {
                        Text(a.formatted(date: .numeric, time: .standard)).foregroundStyle(.secondary)
                    } label: {
                        Text("Added to folder")
                        Text("Managed by macOS")
                    }
                }
            }
            if !model.doc.attachments.isEmpty {
                Section("Attachments") {
                    ForEach(model.doc.attachments) { a in
                        DateRow(
                            title: a.name, subtitle: L("Created"),
                            date: model.item(L("Attachment Date"), \.attachments, a, \.creation), others: others)
                        DateRow(
                            title: a.name, subtitle: L("Modified"),
                            date: model.item(L("Attachment Date"), \.attachments, a, \.modified), others: others)
                    }
                }
            }
            if let s = model.signatures, !s.isEmpty {
                Section {
                    ForEach(s) { x in
                        LabeledContent {
                            Label(
                                x.bestDate?.formatted(date: .numeric, time: .standard) ?? L("Not set"), systemImage: "lock.fill"
                            ).foregroundStyle(.secondary)
                        } label: {
                            Text(x.isTimestamp ? "Timestamp" : "Signature by \(x.signerName)")
                            Text(
                                x.timestamp != nil
                                    ? "Attested by \(x.timestamp?.authority?.commonName ?? "TSA")" : "Claimed by the signer")
                        }
                    }
                } header: {
                    Text("Signatures")
                } footer: {
                    Text("These are cryptographically protected. Changing them would invalidate the signature.").font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .paneForm()
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button("Set All", systemImage: "calendar.badge.checkmark") {
                    target = model.doc.date(.created) ?? .now()
                    settingAll = true
                }.help("Set every date at once")
                    .popover(isPresented: $settingAll, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Set All Dates").font(.headline)
                            Form {
                                DateRow(
                                    title: L("Date"),
                                    date: Binding {
                                        target
                                    } set: {
                                        if let v = $0 { target = v }
                                    }, allowsRemoval: false, others: others)
                            }.formStyle(.columns)
                            HStack {
                                Spacer()
                                Button("Apply Everywhere", action: applyAll).buttonStyle(.glassProminent).keyboardShortcut(
                                    .defaultAction)
                            }
                        }
                        .padding().frame(width: 430)
                    }
            }
        }
    }

    private var others: [(String, PDFDate)] {
        var o: [(String, PDFDate)] = []
        if let d = model.doc.date(.created) { o.append((L("Document created"), d)) }
        if let d = model.doc.date(.modified) { o.append((L("Document modified"), d)) }
        if let d = model.state.file.creation { o.append((L("File created"), .local(d))) }
        if let d = model.state.file.modification { o.append((L("File modified"), .local(d))) }
        return o
    }

    private func bad(_ f: DocumentState.Field) -> String? {
        model.doc.date(f) == nil ? model.doc.text(f).nonEmptyOr("").isEmpty ? nil : model.doc.text(f) : nil
    }

    private func disk(_ n: String, _ p: WritableKeyPath<FileAttributes, Date?>) -> Binding<PDFDate?> {
        Binding {
            model.state.file[keyPath: p].map(PDFDate.local)
        } set: { v in
            model.edit(n, key: n) { $0.file[keyPath: p] = v?.date }
        }
    }

    private struct DateNode: Identifiable { var id: UUID, label: String, tag: String }

    private var xmpDates: [DateNode] {
        var out: [DateNode] = []
        let std = [NS.xmp + "CreateDate", NS.xmp + "ModifyDate"]
        func label(_ n: XMPNode, in parent: String?) -> String {
            if let known = XMPSchema.property(n.ns, n.name)?.label { return known }
            guard let parent else { return n.name }
            return n.name == "when" || n.name == "li" ? parent : "\(parent) · \(n.name)"
        }
        func walk(_ n: XMPNode, _ parent: String?) {
            if XMPSchema.isDate(n), parent != nil || !std.contains(n.ns + n.name) {
                out.append(DateNode(id: n.id, label: label(n, in: parent), tag: n.qualifiedName))
            }
            for (i, child) in (n.children ?? []).enumerated() {
                if n.name == "li" {
                    walk(child, parent ?? "")
                    continue
                }
                let own = XMPSchema.property(n.ns, n.name)?.label ?? n.name
                walk(child, child.name == "li" ? "\(own) \(i + 1)" : own)
            }
        }
        model.doc.xmp?.nodes.forEach { walk($0, nil) }
        return out
    }

    private func xmp(_ n: DateNode) -> Binding<PDFDate?> {
        Binding {
            model.doc.xmp?.node(n.id)?.text.flatMap(PDFDate.init)
        } set: { v in
            model.editDoc(n.label, key: "\(n.id)") { s in
                if let v { s.xmp?.update(n.id) { $0.text = v.isoString } } else { s.xmp?.removeNode(n.id) }
            }
        }
    }

    private func applyAll() {
        let nodes = xmpDates
        let d = target
        model.edit(L("Set All Dates")) { s in
            s.doc.set(.created, date: d)
            s.doc.set(.modified, date: d)
            nodes.forEach { n in s.doc.xmp?.update(n.id) { $0.text = d.isoString } }
            for i in s.doc.info.indices where s.doc.info[i].kind == .date { s.doc.info[i].text = d.pdfString }
            for i in s.doc.attachments.indices {
                s.doc.attachments[i].creation = d
                s.doc.attachments[i].modified = d
            }
            s.file.creation = d.date
            s.file.modification = d.date
        }
        settingAll = false
    }
}

extension XMPPacket {
    func node(_ id: UUID) -> XMPNode? {
        func find(_ l: [XMPNode]) -> XMPNode? {
            for n in l {
                if n.id == id { return n }
                if let c = n.children, let r = find(c) { return r }
            }
            return nil
        }
        return find(nodes)
    }
    mutating func update(_ id: UUID, _ f: (inout XMPNode) -> Void) {
        func go(_ l: inout [XMPNode]) -> Bool {
            for i in l.indices {
                if l[i].id == id {
                    f(&l[i])
                    return true
                }
                if var c = l[i].children, go(&c) {
                    l[i].children = c
                    return true
                }
            }
            return false
        }
        _ = go(&nodes)
    }
    mutating func removeNode(_ id: UUID) {
        func go(_ l: inout [XMPNode]) -> Bool {
            if let i = l.firstIndex(where: { $0.id == id }) {
                l.remove(at: i)
                return true
            }
            for i in l.indices {
                if var c = l[i].children, go(&c) {
                    l[i].children = c
                    return true
                }
            }
            return false
        }
        _ = go(&nodes)
    }
}
