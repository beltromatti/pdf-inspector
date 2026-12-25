import PDFCore
import SwiftUI

struct DisplayView: View {
    var model: DocumentModel

    private func name(_ dict: WritableKeyPath<DocumentState, PDFDict>, _ key: String, _ label: String) -> Binding<String> {
        Binding {
            model.doc[keyPath: dict][key]?.nameValue ?? ""
        } set: { v in
            model.editDoc(label) { $0[keyPath: dict][key] = v.isEmpty ? nil : .name(v) }
        }
    }
    private func flag(_ dict: WritableKeyPath<DocumentState, PDFDict>, _ key: String, _ label: String) -> some View {
        Toggle(
            label,
            isOn: Binding {
                model.doc[keyPath: dict][key]?.boolValue ?? false
            } set: { v in
                model.editDoc(label) { $0[keyPath: dict][key] = v ? .bool(true) : nil }
            })
    }
    private func picker(
        _ label: String, _ dict: WritableKeyPath<DocumentState, PDFDict>, _ key: String, _ options: [(String, String)]
    ) -> some View {
        Picker(label, selection: name(dict, key, label)) {
            Text("Default").tag("")
            ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
        }
    }

    static let languages = [
        "en-US", "en-GB", "it-IT", "fr-FR", "de-DE", "es-ES", "pt-PT", "pt-BR", "nl-NL", "pl-PL", "ro-RO", "el-GR", "ru-RU",
        "zh-CN", "ja-JP", "ar",
    ]

    var body: some View {
        Form {
            Section("Language and Version") {
                LabeledContent("Language") {
                    HStack {
                        TextField(
                            "",
                            text: Binding {
                                model.doc.catalog["Lang"]?.textValue ?? ""
                            } set: { v in
                                model.editDoc(L("Language"), key: "lang") { $0.catalog["Lang"] = v.isEmpty ? nil : .text(v) }
                            }, prompt: Text(verbatim: "en-US")
                        ).labelsHidden().frame(width: 90).multilineTextAlignment(.trailing)
                        Menu("Choose") {
                            ForEach(Self.languages, id: \.self) { l in
                                Button(Locale.current.localizedString(forIdentifier: l) ?? l) {
                                    model.editDoc(L("Language")) { $0.catalog["Lang"] = .text(l) }
                                }
                            }
                        }.fixedSize()
                    }
                }
                Picker("PDF version", selection: model.binding(L("PDF version"), \.doc.version)) {
                    ForEach(
                        ["1.0", "1.1", "1.2", "1.3", "1.4", "1.5", "1.6", "1.7", "2.0"]
                            + (["1.0", "1.1", "1.2", "1.3", "1.4", "1.5", "1.6", "1.7", "2.0"].contains(model.doc.version)
                                ? [] : [model.doc.version]),
                        id: \.self
                    ) { Text($0).tag($0) }
                }
            }
            Section("When Opened") {
                picker(
                    L("Show"), \.catalog, "PageMode",
                    [
                        ("UseNone", L("Document only")), ("UseOutlines", L("Bookmarks")), ("UseThumbs", L("Thumbnails")),
                        ("FullScreen", L("Full screen")), ("UseOC", L("Layers")), ("UseAttachments", L("Attachments")),
                    ])
                picker(
                    L("Layout"), \.catalog, "PageLayout",
                    [
                        ("SinglePage", L("Single page")), ("OneColumn", L("Continuous scroll")),
                        ("TwoColumnLeft", L("Two columns, odd pages left")),
                        ("TwoColumnRight", L("Two columns, odd pages right")), ("TwoPageLeft", L("Two pages, odd pages left")),
                        ("TwoPageRight", L("Two pages, odd pages right")),
                    ])
                openAction
                flag(\.viewer, "DisplayDocTitle", L("Show the title instead of the file name"))
                flag(\.viewer, "FitWindow", L("Fit the window to the first page"))
                flag(\.viewer, "CenterWindow", L("Center the window"))
                flag(\.viewer, "HideToolbar", L("Hide the toolbar"))
                flag(\.viewer, "HideMenubar", L("Hide the menu bar"))
                flag(\.viewer, "HideWindowUI", L("Hide window controls"))
                picker(L("Reading direction"), \.viewer, "Direction", [("L2R", L("Left to right")), ("R2L", L("Right to left"))])
            }
            Section("Printing") {
                picker(
                    L("Scaling"), \.viewer, "PrintScaling",
                    [("None", L("Actual size")), ("AppDefault", L("Let the reader decide"))])
                picker(
                    L("Duplex"), \.viewer, L("Duplex"),
                    [
                        ("Simplex", L("Single-sided")), ("DuplexFlipLongEdge", L("Flip on long edge")),
                        ("DuplexFlipShortEdge", L("Flip on short edge")),
                    ])
                flag(\.viewer, "PickTrayByPDFSize", L("Pick the paper tray by page size"))
                Stepper(
                    value: Binding {
                        model.doc.viewer["NumCopies"]?.intValue ?? 1
                    } set: { v in
                        model.editDoc(L("Copies"), key: "copies") { $0.viewer["NumCopies"] = v > 1 ? .int(v) : nil }
                    }, in: 1...99
                ) {
                    LabeledContent("Copies", value: "\(model.doc.viewer["NumCopies"]?.intValue ?? 1)")
                }
            }
            Section {
                ForEach(0..<2, id: \.self) { i in
                    LabeledContent(i == 0 ? "Permanent ID" : "Version ID") {
                        if model.doc.documentID.count == 2 {
                            HexField(
                                data: Binding {
                                    model.doc.documentID.indices.contains(i) ? model.doc.documentID[i] : Data()
                                } set: { v in
                                    model.editDoc(L("Identifier")) { if $0.documentID.count == 2 { $0.documentID[i] = v } }
                                }
                            ).disabled(i == 0 && locked)
                        } else {
                            Text("None").foregroundStyle(.tertiary)
                        }
                    }
                }
                HStack {
                    Button("Generate New") {
                        model.editDoc(L("New Identifier")) {
                            let a = Self.random()
                            $0.documentID = [locked ? $0.documentID[0] : a, locked ? Self.random() : a]
                        }
                    }
                    if locked {
                        Text("The permanent ID is needed to decrypt this file.").font(.callout).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Identifier")
            }
            Section("Other") {
                TextField(
                    "Base URL for links",
                    text: Binding {
                        model.doc.catalog["URI"]?.dictValue?["Base"]?.textValue ?? ""
                    } set: { v in
                        model.editDoc(L("Base URL"), key: "base") {
                            $0.catalog["URI"] = v.isEmpty ? nil : .dict(["Base": .text(v)])
                        }
                    }, prompt: Text("None"))
                flag(\.markInfo, "Marked", L("Declares accessible structure (Tagged PDF)"))
                flag(\.markInfo, "Suspects", L("Structure needs review"))
                flag(\.markInfo, "UserProperties", L("Contains user properties"))
            }
        }
        .paneForm()
    }

    private var locked: Bool {
        model.file?.isEncrypted == true && model.file?.encryptionAlgorithm != .aes256 && model.doc.documentID.count == 2
    }
    static func random() -> Data { Data((0..<16).map { _ in UInt8.random(in: 0...255) }) }

    @ViewBuilder private var openAction: some View {
        let a = model.doc.catalog["OpenAction"]
        let dest = a?.arrayValue ?? (a?.dictValue?["S"]?.nameValue == "GoTo" ? a?.dictValue?["D"]?.arrayValue : nil)
        if let a, dest == nil {
            LabeledContent {
                Button("Remove", role: .destructive) { model.editDoc(L("Open Action")) { $0.catalog["OpenAction"] = nil } }
            } label: {
                Text("Automatic action")
                Text(a.dictValue?["S"]?.nameValue ?? L("Named destination")).foregroundStyle(.orange)
            }
        } else {
            let page = dest?.first?.refValue.flatMap { r in model.file?.pages.firstIndex { $0.ref.num == r.num } } ?? 0
            let fit = dest.map { $0.count > 1 ? $0[1].nameValue ?? "XYZ" : "XYZ" } ?? ""
            LabeledContent("First page shown") {
                HStack {
                    TextField(
                        "",
                        value: Binding {
                            page + 1
                        } set: {
                            set($0 - 1, fit.isEmpty ? "XYZ" : fit)
                        }, format: .number
                    ).labelsHidden().frame(width: 50).multilineTextAlignment(.trailing)
                    Picker(
                        "",
                        selection: Binding {
                            fit
                        } set: {
                            set(page, $0)
                        }
                    ) {
                        Text("Default").tag("")
                        Text("Inherit zoom").tag("XYZ")
                        Text("Whole page").tag("Fit")
                        Text("Width").tag("FitH")
                        Text("Height").tag("FitV")
                        Text("Content").tag("FitB")
                    }.labelsHidden().fixedSize()
                }
            }
        }
    }
    private func set(_ page: Int, _ fit: String) {
        guard let pages = model.file?.pages, !pages.isEmpty else { return }
        let p = PDFObject.ref(pages[min(max(0, page), pages.count - 1)].ref)
        model.editDoc(L("First page shown")) {
            $0.catalog["OpenAction"] =
                switch fit {
                case "": nil
                case "XYZ": .array([p, .name("XYZ"), .null, .null, .null])
                case "FitH", "FitV": .array([p, .name(fit), .null])
                default: .array([p, .name(fit)])
                }
        }
    }
}

struct HexField: View {
    @Binding var data: Data
    @State private var text = ""
    var body: some View {
        TextField("", text: $text).labelsHidden().font(.callout.monospaced()).multilineTextAlignment(.trailing)
            .foregroundStyle(Data(hexString: text) == nil ? .red : .primary)
            .onChange(of: data, initial: true) { text = data.hexString.lowercased() }
            .onSubmit { if let d = Data(hexString: text), !d.isEmpty { data = d } else { text = data.hexString.lowercased() } }
    }
}
