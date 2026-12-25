import PDFCore
import SwiftUI

struct PagesView: View {
    var model: DocumentModel
    @State private var selection = Set<Int>()
    @State private var editing: Int?

    struct Row: Identifiable { var id: Int, num: Int, label: String, size: String, rotation: Int, boxes: String, edited: Bool }

    private var rows: [Row] {
        let labels = model.doc.labels.sorted { $0.start < $1.start }
        let f = model.file
        return (f?.pages ?? []).enumerated().map { i, p in
            let o = model.doc.pages[p.ref.num]
            func v(_ k: String) -> PDFObject? {
                let x = o?[k] ?? f?.resolve(p.dict[k])
                return x?.isNull == true ? nil : x
            }
            let b = v("CropBox")?.box ?? v("MediaBox")?.box ?? .zero
            let r = v("Rotate")?.intValue ?? 0
            let s = r % 180 == 0 ? b.size : CGSize(width: b.height, height: b.width)
            return Row(
                id: i, num: p.ref.num, label: labels.last { $0.start <= i }?.label(for: i) ?? "\(i + 1)",
                size: "\(mm(s.width)) × \(mm(s.height)) mm" + (paper(s).map { " · \($0)" } ?? ""),
                rotation: ((r % 360) + 360) % 360,
                boxes: ["CropBox", "BleedBox", "TrimBox", "ArtBox"].filter { v($0) != nil }.map { String($0.dropLast(3)) }.joined(
                    separator: ", "), edited: o != nil)
        }
    }

    var body: some View {
        GeometryReader { g in
            VStack(spacing: 0) {
                Form { labels }.formStyle(.grouped).scrollContentBackground(.hidden).frame(
                    height: min(300, 104 + CGFloat(model.doc.labels.count) * 42))
                Table(rows, selection: $selection) {
                    TableColumn("Page") { r in
                        HStack {
                            Text("\(r.id + 1)").monospacedDigit()
                            if r.edited { Circle().fill(.orange).frame(width: 6, height: 6) }
                        }
                    }.width(60)
                    TableColumn("Label") { Text($0.label) }.width(80)
                    TableColumn("Format") { Text($0.size) }.width(min: 150)
                    TableColumn("Rotation") { r in
                        Picker(
                            "",
                            selection: Binding {
                                r.rotation
                            } set: {
                                rotate(selection.contains(r.id) ? selection : [r.id], to: $0)
                            }
                        ) { ForEach([0, 90, 180, 270], id: \.self) { Text("\($0)°").tag($0) } }.labelsHidden().pickerStyle(.menu)
                            .buttonStyle(.borderless)
                    }.width(90)
                    TableColumn("Boxes") { r in
                        HStack {
                            Text(r.boxes.nonEmptyOr(L("None"))).foregroundStyle(.secondary)
                            Spacer()
                            Button("Edit…") { editing = r.id }.buttonStyle(.borderless).popover(
                                isPresented: Binding {
                                    editing == r.id
                                } set: {
                                    if !$0 { editing = nil }
                                }
                            ) { BoxEditor(model: model, page: r.id) }
                        }
                    }.width(min: 150)
                }
                .contextMenu(forSelectionType: Int.self) { s in
                    Button("Rotate Right") { turn(s, 90) }
                    Button("Rotate Left") { turn(s, 270) }
                    Button("Flip Upside Down") { turn(s, 180) }
                }
                .scrollContentBackground(.hidden)
            }.frame(width: g.size.width, height: g.size.height)
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Menu("Rotate", systemImage: "rotate.right") {
                    let s = selection.isEmpty ? Set(0..<model.pageCount) : selection
                    Section(selection.isEmpty ? "All Pages" : "\(selection.count) Selected") {
                        Button("Right") { turn(s, 90) }
                        Button("Left") { turn(s, 270) }
                        Button("Flip Upside Down") { turn(s, 180) }
                    }
                }
            }
        }
    }

    private var labels: some View {
        Section {
            ForEach(model.doc.labels) { r in
                HStack(spacing: 10) {
                    Text("From page").fixedSize()
                    TextField(
                        "",
                        value: Binding {
                            r.start + 1
                        } set: { v in
                            model.editDoc(L("Numbering"), key: "l\(r.id)") { d in
                                if let i = d.labels.firstIndex(where: { $0.id == r.id }) {
                                    d.labels[i].start = min(max(0, v - 1), max(0, model.pageCount - 1))
                                }
                            }
                        }, format: .number
                    ).labelsHidden().frame(width: 48)
                    Picker("", selection: model.item(L("Numbering"), \.labels, r, \.style)) {
                        ForEach(PageLabelRange.Style.allCases) { Text($0.label).tag($0) }
                    }.labelsHidden().fixedSize()
                    TextField("", text: model.item(L("Numbering"), \.labels, r, \.prefix), prompt: Text("Prefix")).labelsHidden()
                        .frame(width: 110)
                    if r.style != .none {
                        HStack(spacing: 4) {
                            Text("from \(r.first)").monospacedDigit().foregroundStyle(.secondary)
                            Stepper("First number", value: model.item(L("Numbering"), \.labels, r, \.first), in: 1...99999)
                                .labelsHidden()
                        }.fixedSize()
                    }
                    Spacer()
                    Text(r.label(for: r.start)).foregroundStyle(.secondary)
                    Button("Remove", systemImage: "minus.circle", role: .destructive) {
                        model.editDoc(L("Remove Range")) { $0.labels.removeAll { $0.id == r.id } }
                    }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            Button("Add Range", systemImage: "plus") {
                model.editDoc(L("New Range")) { s in
                    // The first range has to start on the first page
                    if s.labels.isEmpty {
                        s.labels = [PageLabelRange(start: 0, style: .decimal)]
                    } else {
                        s.labels.append(
                            PageLabelRange(
                                start: min((s.labels.map(\.start).max() ?? 0) + 1, max(0, model.pageCount - 1)), style: .decimal))
                    }
                }
            }.buttonStyle(.borderless)
        } header: {
            Text("Numbering Shown by Readers")
        }
    }

    private func mm(_ v: CGFloat) -> String { (Double(v) / 72 * 25.4).formatted(.number.precision(.fractionLength(0))) }

    private static let papers: [(name: String, short: CGFloat, long: CGFloat)] = [
        ("A3", 841.9, 1190.6), ("A4", 595.3, 841.9), ("A5", 419.5, 595.3), ("B5", 498.9, 708.7), ("Letter", 612, 792),
        ("Legal", 612, 1008),
    ]

    private func paper(_ s: CGSize) -> String? {
        let a = min(s.width, s.height)
        let b = max(s.width, s.height)
        let match = Self.papers.first { abs($0.short - a) < 3 && abs($0.long - b) < 3 }
        return match?.name
    }
    private func rotate(_ s: Set<Int>, to v: Int) {
        let r = rows
        model.editDoc(L("Rotation")) { d in for i in s { d.pages[r[i].num, default: PDFDict()]["Rotate"] = .int(v) } }
    }
    private func turn(_ s: Set<Int>, _ by: Int) {
        let r = rows
        model.editDoc(L("Rotation")) { d in
            for i in s { d.pages[r[i].num, default: PDFDict()]["Rotate"] = .int((r[i].rotation + by) % 360) }
        }
    }
}

extension PDFObject {
    var box: CGRect? {
        guard let a = arrayValue?.compactMap(\.doubleValue), a.count == 4 else { return nil }
        return CGRect(x: min(a[0], a[2]), y: min(a[1], a[3]), width: abs(a[2] - a[0]), height: abs(a[3] - a[1]))
    }
}

struct BoxEditor: View {
    var model: DocumentModel
    var page: Int
    @State private var all = false
    private static let kinds = [
        ("MediaBox", L("Media")), ("CropBox", L("Crop")), ("BleedBox", L("Bleed")), ("TrimBox", L("Trim")), ("ArtBox", L("Art")),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Boxes on Page \(page + 1)").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("mm")
                    Text("X")
                    Text("Y")
                    Text("Width")
                    Text("Height")
                    Text("")
                }.font(.caption).foregroundStyle(.secondary)
                ForEach(Self.kinds, id: \.0) { k, l in
                    let b = box(k)
                    GridRow {
                        Text(l)
                        if let b {
                            field(k, b, \.origin.x)
                            field(k, b, \.origin.y)
                            field(k, b, \.size.width)
                            field(k, b, \.size.height)
                            if k == "MediaBox" {
                                Text("")
                            } else {
                                Button("Remove", systemImage: "minus.circle") { set(k, nil) }.labelStyle(.iconOnly).buttonStyle(
                                    .borderless)
                            }
                        } else {
                            Button("Add") { set(k, box("MediaBox")) }.buttonStyle(.borderless).gridCellColumns(5)
                        }
                    }
                }
            }
            Toggle("Apply to all pages", isOn: $all)
        }
        .padding().frame(width: 430)
    }
    private static func mm(_ v: CGFloat) -> Double { Double(v) * 25.4 / 72.0 }
    private static func points(_ v: Double) -> CGFloat { CGFloat(v * 72.0 / 25.4) }
    private func box(_ k: String) -> CGRect? {
        guard let p = model.file?.pages[page] else { return nil }
        return (model.doc.pages[p.ref.num]?[k] ?? model.file?.resolve(p.dict[k]))?.box
    }
    private func field(_ k: String, _ b: CGRect, _ p: WritableKeyPath<CGRect, CGFloat>) -> some View {
        TextField(
            "",
            value: Binding<Double> {
                Self.mm(b[keyPath: p])
            } set: { v in
                var n = b
                n[keyPath: p] = Self.points(v)
                if n.width > 1, n.height > 1 { set(k, n) }
            }, format: .number.precision(.fractionLength(0...2))
        ).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 66)
    }
    private func set(_ k: String, _ r: CGRect?) {
        let pages = model.file?.pages ?? []
        let targets = all ? pages : [pages[page]]
        var v = PDFObject.null
        if let r {
            let edges: [CGFloat] = [r.minX, r.minY, r.maxX, r.maxY]
            v = .array(edges.map { (e: CGFloat) -> PDFObject in .real((Double(e) * 1000.0).rounded() / 1000.0) })
        }
        model.editDoc(L("Boxes"), key: "box") { d in for p in targets { d.pages[p.ref.num, default: PDFDict()][k] = v } }
    }
}
