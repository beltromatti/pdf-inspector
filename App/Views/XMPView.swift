import PDFCore
import SwiftUI

struct XMPView: View {
    var model: DocumentModel
    @State private var mode = 0
    @State private var draft = ""
    @State private var error: String?
    @State private var adding = false

    var body: some View {
        Group {
            if model.doc.xmpBroken != nil {
                source
            } else if model.doc.xmp == nil {
                ContentUnavailableView {
                    Label("No XMP Packet", systemImage: "chevron.left.forwardslash.chevron.right")
                } description: {
                    Text("XMP holds richer metadata than the Info dictionary, such as rights, history and PDF/A conformance.")
                } actions: {
                    Button("Create from Existing Metadata") { model.editDoc(L("Create XMP")) { $0.syncXMPFromInfo() } }
                        .buttonStyle(.glassProminent)
                }
            } else if mode == 0 {
                properties
            } else {
                source
            }
        }
        .toolbar {
            if model.doc.xmp != nil {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $mode) {
                        Text("Properties").tag(0)
                        Text("XML").tag(1)
                    }.pickerStyle(.segmented).fixedSize()
                }
                ToolbarItem(placement: .automatic) {
                    Button("Add Property", systemImage: "plus") { adding = true }.popover(
                        isPresented: $adding, arrowEdge: .bottom
                    ) { AddXMPProperty(model: model) { adding = false } }
                }
            }
            MetadataMenu(model: model)
        }
        .onChange(of: mode, initial: true) {
            draft = model.doc.xmpBroken ?? model.doc.xmp?.xml(padding: false) ?? ""
            error = nil
        }
    }

    private var properties: some View {
        let nodes = model.doc.xmp?.nodes ?? []
        let groups = Dictionary(grouping: nodes, by: \.ns)
        let order = XMPSchema.all.map(\.ns)
        let keys = groups.keys.sorted { (order.firstIndex(of: $0) ?? 99, $0) < (order.firstIndex(of: $1) ?? 99, $1) }
        return Form {
            ForEach(keys, id: \.self) { ns in
                Section {
                    ForEach(groups[ns]!) { n in XMPRow(model: model, node: n, depth: 0) }
                } header: {
                    HStack {
                        Text(XMPSchema.title(for: ns) ?? groups[ns]![0].prefix)
                        Text(ns).font(.caption.monospaced()).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .paneForm()
    }

    private var source: some View {
        VStack(spacing: 0) {
            CodeEditor(text: $draft)
            HStack {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).lineLimit(2)
                } else {
                    Text("Edits take effect when you apply them.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Apply") {
                    do {
                        let x = try XMPPacket(data: Data(draft.utf8))
                        model.editDoc(L("Edit XML")) {
                            $0.xmp = x
                            $0.xmpBroken = nil
                        }
                        error = nil
                        mode = 0
                    } catch { self.error = error.localizedDescription }
                }
                .buttonStyle(.glassProminent)
            }
            .font(.callout).padding(12)
        }
    }
}

struct XMPRow: View {
    var model: DocumentModel
    var node: XMPNode
    var depth: Int
    @State private var open = true

    private var known: XMPSchema.Property? { XMPSchema.property(node.ns, node.name) }
    private var label: String {
        node.name == "li"
            ? node.lang.map { $0 == "x-default" ? L("Default") : Locale.current.localizedString(forIdentifier: $0) ?? $0 }
                ?? L("Item") : known?.label ?? Self.fields[node.name] ?? node.name
    }
    static let fields = [
        "action": L("Action"), "when": L("When"), "softwareAgent": L("Application"), "instanceID": L("Instance ID"),
        "documentID": L("Document ID"), "originalDocumentID": L("Original ID"), "changed": L("Changed parts"),
        "parameters": L("Parameters"), "renditionClass": L("Rendition class"),
    ]
    private func update(_ f: @escaping (inout XMPNode) -> Void) {
        model.editDoc(label, key: "\(node.id)") { $0.xmp?.update(node.id, f) }
    }
    private func remove() { withAnimation(.snappy) { model.editDoc(L("Remove \(label)")) { $0.xmp?.removeNode(node.id) } } }

    var body: some View {
        if let kids = node.children {
            // A single default value is edited in place, without nesting
            if case .array(.alt, let i) = node.value, i.count == 1, i[0].text != nil {
                leaf(i[0]).contextMenu { menu }
            } else {
                DisclosureGroup(isExpanded: $open) {
                    ForEach(kids) { XMPRow(model: model, node: $0, depth: depth + 1) }
                    if case .array(let k, let items) = node.value {
                        Button("Add Item", systemImage: "plus") {
                            update { n in
                                let new: XMPNode =
                                    if let s = items.last, case .structure(let f) = s.value {
                                        {
                                            var c = XMPNode(
                                                ns: NS.rdf, prefix: "rdf", name: "li",
                                                value: .structure(
                                                    f.map {
                                                        XMPNode(ns: $0.ns, prefix: $0.prefix, name: $0.name, value: .simple(""))
                                                    }))
                                            c.id = UUID()
                                            return c
                                        }()
                                    } else {
                                        .text(
                                            "", lang: k == .alt ? Locale.current.language.languageCode?.identifier ?? "en" : nil)
                                    }
                                n.children = items + [new]
                            }
                        }
                        .buttonStyle(.borderless).frame(maxWidth: .infinity, alignment: .leading)
                    }
                } label: {
                    HStack {
                        Text(label)
                        Text(node.name == "li" ? "" : node.qualifiedName).font(.caption.monospaced()).foregroundStyle(.tertiary)
                        Spacer()
                        Text("\(kids.count)").foregroundStyle(.secondary)
                    }
                }
                .contextMenu { menu }
            }
        } else {
            leaf(node).contextMenu { menu }
        }
    }

    @ViewBuilder private var menu: some View {
        if case .array(.alt, let i) = node.value {
            Menu("Add Translation") {
                ForEach(
                    ["en", "it", "fr", "de", "es", "pt", "zh", "ja"].filter { l in !i.contains { $0.lang == l } }, id: \.self
                ) { l in
                    Button(Locale.current.localizedString(forIdentifier: l) ?? l) {
                        update { $0.children = i + [.text("", lang: l)] }
                    }
                }
            }
        }
        Button("Remove", systemImage: "trash", role: .destructive, action: remove)
    }

    @ViewBuilder private func leaf(_ n: XMPNode) -> some View {
        let text = Binding {
            n.text ?? ""
        } set: { v in
            model.editDoc(label, key: "\(n.id)") { $0.xmp?.update(n.id) { $0.text = v } }
        }
        if XMPSchema.isDate(n) || { if case .date? = known?.type { true } else { false } }() {
            DateRow(
                title: label, subtitle: node.name == "li" ? nil : node.qualifiedName,
                date: Binding {
                    PDFDate(text.wrappedValue)
                } set: {
                    if let v = $0 { text.wrappedValue = v.isoString } else { remove() }
                }, invalidText: text.wrappedValue)
        } else {
            LabeledContent {
                HStack {
                    switch known?.type {
                    case .bool?:
                        Toggle(
                            "",
                            isOn: Binding {
                                text.wrappedValue == "True"
                            } set: {
                                text.wrappedValue = $0 ? "True" : "False"
                            }
                        ).labelsHidden()
                    case .choice(let o)?:
                        Picker("", selection: text) {
                            ForEach(o + (o.contains(text.wrappedValue) ? [] : [text.wrappedValue]), id: \.self) {
                                Text($0).tag($0)
                            }
                        }.labelsHidden().fixedSize()
                    default:
                        TextField(label, text: text, axis: .vertical).labelsHidden().lineLimit(1...6).multilineTextAlignment(
                            .trailing)
                    }
                    Button("Remove", systemImage: "minus.circle", role: .destructive, action: remove).labelStyle(.iconOnly)
                        .buttonStyle(.borderless).foregroundStyle(.tertiary)
                }
            } label: {
                Text(label)
                if node.name != "li" { Text(node.qualifiedName).font(.caption.monospaced()) }
            }
        }
    }
}

struct AddXMPProperty: View {
    var model: DocumentModel
    var close: () -> Void
    @State private var query = ""
    @State private var custom = false
    @State private var ns = "http://ns.adobe.com/pdfx/1.3/"
    @State private var prefix = "pdfx"
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if custom {
                Form {
                    TextField("Namespace", text: $ns)
                    TextField("Prefix", text: $prefix)
                    TextField("Name", text: $name)
                }
                HStack {
                    Button("Back") { withAnimation { custom = false } }
                    Spacer()
                    Button("Add") {
                        add(
                            ns.trimmingCharacters(in: .whitespaces), prefix, name.replacingOccurrences(of: " ", with: ""),
                            .simple(""))
                    }.buttonStyle(.glassProminent).disabled(!valid)
                }
            } else {
                TextField("Search properties", text: $query).textFieldStyle(.roundedBorder)
                List {
                    ForEach(XMPSchema.all) { s in
                        let items = s.properties.filter { p in
                            model.doc.xmp?[p.ns, p.name] == nil
                                && (query.isEmpty || p.label.localizedCaseInsensitiveContains(query)
                                    || p.name.localizedCaseInsensitiveContains(query))
                        }
                        if !items.isEmpty {
                            Section(s.title) {
                                ForEach(items) { p in
                                    Button {
                                        add(p.ns, p.prefix, p.name, initial(p.type))
                                    } label: {
                                        HStack {
                                            Text(p.label)
                                            Spacer()
                                            Text("\(p.prefix):\(p.name)").font(.caption.monospaced()).foregroundStyle(.tertiary)
                                        }.contentShape(.rect)
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden).frame(height: 320)
                Button("Custom Property…", systemImage: "slider.horizontal.3") { withAnimation { custom = true } }.buttonStyle(
                    .borderless)
            }
        }
        .padding().frame(width: 380)
    }

    private var valid: Bool {
        let ok: (String) -> Bool = { $0.range(of: #"^[A-Za-z_][\w.\-]*$"#, options: .regularExpression) != nil }
        return ok(name) && ok(prefix) && !ns.isEmpty && model.doc.xmp?[ns, name] == nil
    }
    private func initial(_ t: XMPSchema.ValueType) -> XMPNode.Value {
        switch t {
        case .langAlt: .array(.alt, [.text("", lang: "x-default")])
        case .bag: .array(.bag, [.text("")])
        case .seq: .array(.seq, [.text("")])
        case .date: .simple(PDFDate.now().isoString)
        case .bool: .simple("True")
        case .choice(let c): .simple(c[0])
        case .integer: .simple("1")
        case .uri, .text: .simple("")
        }
    }
    private func add(_ ns: String, _ p: String, _ n: String, _ v: XMPNode.Value) {
        withAnimation(.snappy) {
            model.editDoc(L("Add \(n)")) { $0.xmp?.nodes.append(XMPNode(ns: ns, prefix: p, name: n, value: v)) }
        }
        close()
    }
}
