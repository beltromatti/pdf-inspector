import PDFCore
import SwiftUI

/// Explorer for internal objects: everything the PDF contains, editable as text.
struct StructureView: View {
    var model: DocumentModel

    struct Node: Identifiable, Hashable {
        var path: String, label: String, value: PDFObject, ref: ObjRef?
        var id: String { path }
        static func == (a: Node, b: Node) -> Bool { a.path == b.path }
        func hash(into h: inout Hasher) { h.combine(path) }
    }

    @State private var mode = 0
    @State private var selected: Int?
    @State private var draft = ""
    @State private var error: String?
    @State private var stream = 0
    @State private var filter = ""
    @State private var index: [(num: Int, title: String)] = []

    private func object(_ n: Int) -> PDFObject? { model.doc.objects[n] ?? model.file?.object(n) }

    var body: some View {
        GeometryReader { g in
            HSplitView {
                VStack(spacing: 0) {
                    Picker("View", selection: $mode) {
                        Text("Tree").tag(0)
                        Text("All Objects").tag(1)
                    }.pickerStyle(.segmented).labelsHidden().padding(10)
                    if mode == 0 { tree } else { list }
                }
                .frame(minWidth: 260, idealWidth: 340, maxWidth: 520)
                editor.frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            }.frame(width: g.size.width, height: g.size.height)
        }
        .onChange(of: selected) { load() }
        .task {
            guard let f = model.file else { return }
            index = await Task.detached { f.objectNumbers.map { n in (n, Self.title(f.object(n))) } }.value
            if selected == nil { selected = f.trailerRoot }
        }
    }

    // MARK: Navigation

    private var tree: some View {
        List(selection: Binding<String?>(get: { nil }, set: { _ in })) {
            if let f = model.file {
                TreeRow(
                    node: Node(path: "Root", label: L("Catalog"), value: f.trailerObject("Root") ?? .null, ref: nil),
                    resolve: object, selected: $selected, depth: 0)
                TreeRow(
                    node: Node(path: "Info", label: "Info", value: f.trailerObject("Info") ?? .null, ref: nil), resolve: object,
                    selected: $selected, depth: 0)
            }
        }
        .listStyle(.inset).scrollContentBackground(.hidden)
    }

    private var list: some View {
        let shown =
            filter.isEmpty ? index : index.filter { "\($0.num)" == filter || $0.title.localizedCaseInsensitiveContains(filter) }
        return VStack(spacing: 0) {
            TextField("Filter by number or type", text: $filter).textFieldStyle(.roundedBorder).padding(.horizontal, 10).padding(
                .bottom, 8)
            List(shown, id: \.num, selection: $selected) { o in
                HStack {
                    Text("\(o.num)").monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                    Text(o.title).lineLimit(1)
                    if model.doc.objects[o.num] != nil { Circle().fill(.orange).frame(width: 6, height: 6) }
                }
            }
            .listStyle(.inset).scrollContentBackground(.hidden)
        }
    }

    nonisolated static func title(_ o: PDFObject?) -> String {
        guard let o else { return L("Empty") }
        let d = o.dictValue
        let t = [d?["Type"]?.nameValue, d?["Subtype"]?.nameValue].compactMap { $0 }.joined(separator: " · ")
        switch o {
        case .stream(let s): return (t.isEmpty ? "Stream" : t) + " · " + s.raw.count.bytes
        case .dict: return t.isEmpty ? L("Dictionary · ") + (d?.keys.prefix(3).joined(separator: ", ") ?? "") : t
        case .array(let a): return L("Array · \(a.count)")
        default: return String(PDFSyntax.pretty(o).prefix(60))
        }
    }

    // MARK: Editor

    @ViewBuilder private var editor: some View {
        if let n = selected, let o = object(n) {
            VStack(spacing: 0) {
                HStack {
                    Text("Object \(n)").font(.headline)
                    Text(Self.title(o)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    if case .stream(let s) = o {
                        Picker("", selection: $stream) {
                            Text("Dictionary").tag(0)
                            Text("Content").tag(1)
                        }.pickerStyle(.segmented).labelsHidden().fixedSize()
                        Button("Export Content", systemImage: "square.and.arrow.up") { export(s, n) }.labelStyle(.iconOnly)
                    }
                }
                .padding(12)
                Divider()
                if stream == 1, case .stream(let s) = o {
                    CodeEditor(text: .constant(content(s)), editable: false, wraps: true)
                } else {
                    CodeEditor(text: $draft)
                }
                HStack {
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).lineLimit(2)
                    } else {
                        Text("For experts. A mistake here can make the document unreadable.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.doc.objects[n] != nil {
                        Button("Revert") {
                            model.editDoc(L("Revert Object \(n)")) { $0.objects[n] = nil }
                            load()
                        }
                    }
                    Button("Apply") { apply(n, o) }.buttonStyle(.glassProminent).disabled(
                        stream == 1 || draft == PDFSyntax.pretty(o))
                }
                .font(.callout).padding(12)
            }
        } else {
            ContentUnavailableView("Choose an Object", systemImage: "point.3.connected.trianglepath.dotted")
        }
    }

    private func load() {
        stream = 0
        error = nil
        draft = selected.flatMap(object).map { PDFSyntax.pretty($0) } ?? ""
    }

    private func apply(_ n: Int, _ old: PDFObject) {
        do {
            var new = try PDFSyntax.parse(draft)
            if case .stream(let s) = old {
                guard let d = new.dictValue else { throw PDFError.syntax(L("a stream needs a dictionary")) }
                new = .stream(PDFStream(dict: d, raw: s.raw))
            }
            model.editDoc(L("Object \(n)")) { $0.objects[n] = new }
            load()
        } catch { self.error = error.localizedDescription }
    }

    private func content(_ s: PDFStream) -> String {
        guard let d = model.file?.decoded(s) else {
            return L("Data in a compressed image format (\(s.raw.count.bytes)). Use Export to save it.")
        }
        let head = d.prefix(200_000)
        let printable = head.prefix(2000).filter { $0 == 10 || $0 == 13 || $0 == 9 || ($0 >= 32 && $0 < 127) }.count
        let more = d.count > head.count ? L("\n\n… \((d.count - head.count).bytes) more") : ""
        if Double(printable) > Double(min(2000, head.count)) * 0.85 {
            return (String(data: head, encoding: .utf8) ?? String(data: head, encoding: .isoLatin1) ?? "") + more
        }
        let bytes = [UInt8](d.prefix(16384))
        return stride(from: 0, to: bytes.count, by: 16).map { i in
            let r = bytes[i..<min(i + 16, bytes.count)]
            return String(format: "%08X  ", i)
                + r.map { String(format: "%02X", $0) }.joined(separator: " ").padding(toLength: 49, withPad: " ", startingAt: 0)
                + String(r.map { $0 >= 32 && $0 < 127 ? Character(Unicode.Scalar($0)) : "." })
        }.joined(separator: "\n") + (d.count > 16384 ? L("\n\n… \((d.count - 16384).bytes) more") : "")
    }

    private func export(_ s: PDFStream, _ n: Int) {
        let d = model.file?.decoded(s)
        let jpeg = s.dict["Filter"]?.nameValue == "DCTDecode"
        guard
            let u = Panels.save(name: L("object-\(n)") + (d == nil ? (jpeg ? ".jpg" : ".bin") : ".bin"), in: model.url, type: nil)
        else { return }
        do { try (d ?? s.raw).write(to: u) } catch { model.fail(L("Export Failed"), error) }
    }
}

private struct TreeRow: View {
    var node: StructureView.Node
    var resolve: (Int) -> PDFObject?
    @Binding var selected: Int?
    var depth: Int
    @State private var open = false

    private var target: PDFObject { if case .ref(let r) = node.value { resolve(r.num) ?? .null } else { node.value } }
    private var ref: ObjRef? { node.value.refValue }

    var body: some View {
        let t = target
        if hasKids(t), depth < 40 {
            DisclosureGroup(isExpanded: $open) {
                if open { ForEach(kids(t)) { TreeRow(node: $0, resolve: resolve, selected: $selected, depth: depth + 1) } }
            } label: {
                label(t)
            }
        } else {
            label(t)
        }
    }

    private func label(_ t: PDFObject) -> some View {
        Button {
            if let r = ref { selected = r.num } else { withAnimation(.snappy) { open.toggle() } }
        } label: {
            HStack(spacing: 6) {
                Text(node.label).fontWeight(.medium)
                Text(short(t)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                if let r = ref {
                    Text("\(r.num)").font(.caption.monospacedDigit()).foregroundStyle(
                        selected == r.num ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func hasKids(_ t: PDFObject) -> Bool { !(t.dictValue?.isEmpty ?? true) || !(t.arrayValue?.isEmpty ?? true) }
    private func kids(_ t: PDFObject) -> [StructureView.Node] {
        if let d = t.dictValue {
            return d.pairs.map { .init(path: node.path + "/" + $0.key, label: $0.key, value: $0.value, ref: nil) }
        }
        let a = t.arrayValue ?? []
        return a.prefix(500).enumerated().map {
            .init(path: node.path + "[\($0.offset)]", label: "\($0.offset)", value: $0.element, ref: nil)
        }
    }
    private func short(_ t: PDFObject) -> String {
        switch t {
        case .string: t.textValue ?? ""
        case .dict, .stream, .array: StructureView.title(t)
        default: PDFSyntax.pretty(t)
        }
    }
}

extension PDFFile {
    func trailerObject(_ k: String) -> PDFObject? { trailer[k] }
    var trailerRoot: Int? { trailer["Root"]?.refValue?.num }
}
