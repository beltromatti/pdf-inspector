import PDFCore
import PDFKit
import SwiftUI

struct DocumentWindow: View {
    @State private var model: DocumentModel
    @State private var columns = NavigationSplitViewVisibility.all

    init(url: URL) { _model = State(initialValue: DocumentModel(url: url)) }

    var body: some View {
        content
            .frame(minWidth: 820, minHeight: 540)
            .navigationTitle(model.url.lastPathComponent)
            .navigationSubtitle(model.phase == .ready ? subtitle : "")
            .navigationDocument(model.url)
            .focusedSceneValue(model)
            .background(WindowDirtyFlag(dirty: model.isDirty))
            .task {
                if model.phase == .loading { await model.load() }
                Router.shared.models[ObjectIdentifier(model)] = .init(model: model)
            }
            .dropDestination(for: URL.self) { urls, _ in
                if model.pane == .attachments, model.phase == .ready { model.attach(urls) } else { Router.shared.open(urls) }
                return true
            }
            .modifier(DocumentDialogs(model: model))
    }

    private var content: some View {
        Group {
            switch model.phase {
            case .loading: ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .locked(let wrong):
                UnlockView(name: model.url.lastPathComponent, wrong: wrong) { pw in await model.load(password: pw) }
            case .failed(let why):
                ContentUnavailableView {
                    Label("The Document Could Not Be Opened", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(why)
                } actions: {
                    Button("Choose Another File…") { Router.shared.choose() }.buttonStyle(.glass)
                }
            case .ready: split
            }
        }
    }

    private var subtitle: String {
        [
            model.pageCount == 1 ? L("1 page") : L("\(model.pageCount) pages"), "PDF \(model.doc.version)",
            model.isEnvelope ? L("P7M envelope") : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }

    private var split: some View {
        @Bindable var model = model
        return NavigationSplitView(columnVisibility: $columns) {
            Sidebar(model: model).navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 300)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) { SaveBar(model: model) }
                .inspector(isPresented: $model.showPreview) {
                    PreviewPane(model: model).inspectorColumnWidth(min: 240, ideal: 320, max: 560)
                }
        }
        .searchable(text: $model.search, placement: .toolbar, prompt: "Search metadata")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Sign", systemImage: "signature") { model.signing = SigningRequest() }.help("Sign digitally")
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItemGroup(placement: .primaryAction) {
                ShareLink(item: model.url).help("Share the saved file")
                Button("Preview", systemImage: "sidebar.trailing") { model.showPreview.toggle() }.help("Show or hide the preview")
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if !model.search.isEmpty {
            SearchResults(model: model)
        } else {
            Group {
                switch model.pane ?? .overview {
                case .overview: OverviewView(model: model)
                case .info: InfoView(model: model)
                case .dates: DatesView(model: model)
                case .xmp: XMPView(model: model)
                case .file: FileView(model: model)
                case .display: DisplayView(model: model)
                case .pages: PagesView(model: model)
                case .attachments: AttachmentsView(model: model)
                case .signatures: SignaturesView(model: model)
                case .security: SecurityView(model: model)
                case .privacy: PrivacyView(model: model)
                case .history: HistoryView(model: model)
                case .structure: StructureView(model: model)
                }
            }
            .id(model.pane)
            .transition(.opacity)
            .animation(.easeOut(duration: 0.16), value: model.pane)
        }
    }
}

/// Signing sheet, alerts and confirmations attached to a document window.
private struct DocumentDialogs: ViewModifier {
    @Bindable var model: DocumentModel

    private var isConfirming: Binding<Bool> {
        Binding {
            model.confirmation != nil
        } set: {
            if !$0 { model.confirmation = nil }
        }
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: $model.signing) { SignSheet(model: model, request: $0) }
            .alert(item: $model.problem) { Alert(title: Text($0.title), message: Text($0.message)) }
            .confirmationDialog(
                model.confirmation?.title ?? "",
                isPresented: isConfirming, presenting: model.confirmation
            ) { c in
                Button(c.action, role: c.destructive ? .destructive : nil, action: c.run)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text($0.message)
            }
            .dismissalConfirmationDialog("“\(model.url.lastPathComponent)” has unsaved changes", shouldPresent: model.isDirty) {
                Button("Close Without Saving", role: .destructive) {}
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("If you close now, your changes will be lost.")
            }
    }
}

struct Sidebar: View {
    @Bindable var model: DocumentModel
    var body: some View {
        List(
            selection: Binding {
                model.pane
            } set: {
                model.search = ""
                if let v = $0 { model.pane = v }
            }
        ) {
            ForEach(Pane.groups, id: \.panes) { g in
                if let t = g.title { Section(t) { rows(g.panes) } } else { rows(g.panes) }
            }
        }
        .listStyle(.sidebar)
    }
    private func rows(_ panes: [Pane]) -> some View {
        ForEach(panes) { p in
            Label {
                HStack {
                    Text(p.title)
                    Spacer(minLength: 4)
                    if model.changes.contains(where: { $0.section == p }) {
                        Circle().fill(.orange).frame(width: 7, height: 7).transition(.scale.combined(with: .opacity))
                            .accessibilityLabel("Modified")
                    }
                    if let n = badge(p) { Text(n).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
                }
            } icon: {
                Image(systemName: icon(p))
            }
            .tag(p)
        }
    }
    private func icon(_ p: Pane) -> String { p == .security && model.file?.isEncrypted == true ? "lock.fill" : p.icon }
    private func badge(_ p: Pane) -> String? {
        let n: Int =
            switch p {
            case .attachments: model.doc.attachments.count + (model.scan?.annotationAttachments.count ?? 0)
            case .signatures: (model.signatures?.count ?? 0) + (model.envelope?.signers.count ?? 0)
            case .history: (model.file?.revisions.count ?? 1) - 1 > 0 ? model.file!.revisions.count : 0
            default: 0
            }
        return n > 0 ? String(n) : nil
    }
}

/// Floating bar that appears only when there is something to save or report.
struct SaveBar: View {
    var model: DocumentModel
    @State private var showChanges = false
    @AppStorage(Prefs.saveMode) private var mode = SaveMode.automatic
    @Namespace private var ns

    var body: some View {
        GlassEffectContainer(spacing: 14) {
            HStack(spacing: 10) {
                switch model.activity {
                case .working(let t):
                    pill {
                        ProgressView().controlSize(.small)
                        Text(t)
                    }
                case .done(let t):
                    pill {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).symbolEffect(.bounce, value: t)
                        Text(t)
                    }
                case .idle:
                    if model.isDirty {
                        dirty
                    } else if model.isEnvelope {
                        pill {
                            Image(systemName: "envelope.badge.shield.half.filled")
                            Text("PDF opened from a P7M envelope")
                            Button("Extract PDF…") { model.saveAs() }.buttonStyle(.glassProminent)
                        }
                    }
                }
            }
        }
        .animation(.bouncy(duration: 0.4), value: model.activity)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
    }

    private func pill<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 9) { c() }.padding(.horizontal, 18).padding(.vertical, 11).glassEffect(.regular, in: .capsule)
            .glassEffectID("bar", in: ns)
            .transition(.blurReplace.combined(with: .move(edge: .bottom)))
    }

    private var dirty: some View {
        HStack(spacing: 10) {
            Button {
                showChanges.toggle()
            } label: {
                Label(model.changes.count == 1 ? "1 change" : "\(model.changes.count) changes", systemImage: "pencil.line")
                    .contentTransition(.numericText())
            }
            .buttonStyle(.plain).padding(.leading, 8)
            .popover(isPresented: $showChanges, arrowEdge: .top) { changeList }
            Button("Revert") { model.revert() }.buttonStyle(.glass)
            Menu {
                Picker("Save method", selection: $mode) { ForEach(SaveMode.allCases) { Text($0.label).tag($0) } }.pickerStyle(
                    .inline)
                Divider()
                Button("Save a Copy…") { model.saveAs() }
            } label: {
                Text("Save")
            } primaryAction: {
                model.save()
            }
            .menuStyle(.button).buttonStyle(.glassProminent).fixedSize()
        }
        .padding(8)
        .glassEffect(.regular.interactive(), in: .capsule).glassEffectID("bar", in: ns)
        .transition(.blurReplace.combined(with: .move(edge: .bottom)))
    }

    private var changeList: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.changes) { c in
                Button {
                    model.search = ""
                    model.pane = c.section
                    showChanges = false
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: c.section.icon).foregroundStyle(.tint).frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.label)
                            if !c.detail.isEmpty { Text(c.detail).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            Divider()
            Label(
                model.effectiveMode == .incremental
                    ? "Changes will be appended. Signatures and previous versions stay intact."
                    : "The file will be rewritten. Previous values will not be recoverable.",
                systemImage: model.effectiveMode == .incremental ? "plus.rectangle.on.rectangle" : "doc.badge.gearshape"
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding().frame(width: 320, alignment: .leading)
    }
}

struct UnlockView: View {
    var name: String, wrong: Bool
    var unlock: (String) async -> Void
    @State private var pw = ""
    @State private var busy = false
    @FocusState private var focus: Bool
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.doc.fill").font(.system(size: 54)).foregroundStyle(.tint).symbolEffect(.bounce, value: wrong)
            Text("“\(name)” is protected").font(.title2.bold())
            Text("Enter the user or owner password.").foregroundStyle(.secondary)
            HStack {
                SecureField("Password", text: $pw).textFieldStyle(.roundedBorder).frame(width: 240).focused($focus).onSubmit(go)
                Button("Unlock", action: go).buttonStyle(.glassProminent).disabled(busy)
            }
            .controlSize(.large)
            Text(wrong ? "Wrong password. Try again." : " ").foregroundStyle(.red)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { focus = true }
    }
    private func go() {
        busy = true
        Task {
            await unlock(pw)
            busy = false
        }
    }
}

/// Shows the unsaved changes dot in the close button.
struct WindowDirtyFlag: NSViewRepresentable {
    var dirty: Bool
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) { DispatchQueue.main.async { v.window?.isDocumentEdited = dirty } }
}

struct PreviewPane: View {
    var model: DocumentModel
    var body: some View {
        if let pdf = model.pdf {
            PDFPreview(document: pdf)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct PDFPreview: NSViewRepresentable {
    var document: PDFDocument
    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.backgroundColor = .clear
        v.pageShadowsEnabled = true
        v.document = document
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) { if v.document !== document { v.document = document } }
}

struct SearchResults: View {
    var model: DocumentModel
    var body: some View {
        let hits = model.hits(model.search)
        if hits.isEmpty {
            ContentUnavailableView.search(text: model.search)
        } else {
            List(hits) { h in
                Button {
                    model.pane = h.pane
                    model.search = ""
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: h.pane.icon).foregroundStyle(.tint).frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(h.label)
                            Text(h.value).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Text(h.pane.title).font(.caption).foregroundStyle(.tertiary)
                    }
                    .contentShape(.rect).padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
            .scrollContentBackground(.hidden)
        }
    }
}
