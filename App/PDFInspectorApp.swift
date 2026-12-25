import PDFCore
import SwiftUI
import UniformTypeIdentifiers

@main
enum Launcher {
    static func main() {
        AppLanguage.applyDefault()
        PDFInspectorApp.main()
    }
}

struct PDFInspectorApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    init() {
        // Start clean every time. Reopening old and possibly confidential documents would be unwelcome.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true, "NSQuitAlwaysKeepsWindows": false])
    }

    var body: some Scene {
        Window("PDF Inspector", id: "welcome") { WelcomeView() }
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentSize)
            .windowBackgroundDragBehavior(.enabled)
            .defaultPosition(.center)
            .restorationBehavior(.disabled)
            .commands { AppCommands() }

        WindowGroup(id: "document", for: URL.self) { $url in
            if let url { DocumentWindow(url: url).id(url) }
        }
        .defaultSize(width: 1080, height: 760)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .windowToolbarStyle(.unified)

        Settings { SettingsView() }
    }
}

/// Receives files opened from Finder and routes them to SwiftUI windows.
@MainActor @Observable
final class Router {
    static let shared = Router()
    var openDocument: ((URL) -> Void)? {
        didSet {
            if let openDocument {
                pending.forEach(openDocument)
                pending = []
            }
        }
    }
    private var pending: [URL] = []
    /// True once a document has been requested, so the welcome window can go away.
    private(set) var hasOpened = false
    var models: [ObjectIdentifier: Weak] = [:]
    struct Weak { weak var model: DocumentModel? }

    static let launch = ProcessInfo.processInfo.systemUptime
    static let types: [UTType] = [.pdf] + (UTType(filenameExtension: "p7m").map { [$0] } ?? [])

    func open(_ urls: [URL]) {
        for u in urls
        where ["pdf", "p7m", "ai", "fdf"].contains(u.pathExtension.lowercased())
            || (try? FileHandle(forReadingFrom: u).read(upToCount: 1024)).map({ PDFFile.isPDF($0) }) == true
        {
            hasOpened = true
            if let openDocument { openDocument(u.standardizedFileURL) } else { pending.append(u.standardizedFileURL) }
        }
    }
    func choose() { open(Panels.open(types: Self.types, message: L("Choose one or more PDFs"), multiple: true)) }
    var dirtyModels: [DocumentModel] { models.values.compactMap(\.model).filter(\.isDirty) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ n: Notification) {
        _ = Router.launch
        UserDefaults.standard.register(defaults: [
            Prefs.tsaURL: TimestampServer.presets[0].url, Prefs.saveMode: SaveMode.automatic.rawValue,
        ])
        NSWindow.allowsAutomaticWindowTabbing = true
    }
    func application(_ app: NSApplication, open urls: [URL]) { Router.shared.open(urls) }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { true }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        let n = Router.shared.dirtyModels.count
        guard n > 0 else { return .terminateNow }
        let a = NSAlert()
        a.messageText = n == 1 ? L("One document has unsaved changes") : L("\(n) documents have unsaved changes")
        a.informativeText = L("If you quit now, your changes will be lost.")
        a.addButton(withTitle: L("Cancel"))
        a.addButton(withTitle: L("Quit Without Saving")).hasDestructiveAction = true
        return a.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
}

struct AppCommands: Commands {
    @FocusedValue(DocumentModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some Commands {
        let _ = connect()
        CommandGroup(replacing: .newItem) {
            Button("Open…", systemImage: "folder") { Router.shared.choose() }.keyboardShortcut("o")
            Menu("Open Recent", systemImage: "clock") {
                ForEach(NSDocumentController.shared.recentDocumentURLs, id: \.self) { u in
                    Button(u.lastPathComponent) { Router.shared.open([u]) }
                }
                Divider()
                Button("Clear Menu") { NSDocumentController.shared.clearRecentDocuments(nil) }
            }
            Button("Welcome to PDF Inspector", systemImage: "macwindow") { openWindow(id: "welcome") }.keyboardShortcut(
                "0", modifiers: [.command, .shift])
        }
        CommandGroup(after: .newItem) {
            Divider()
            Button("Save", systemImage: "square.and.arrow.down") { model?.save() }.keyboardShortcut("s").disabled(
                !(model?.isDirty ?? false) && !(model?.isEnvelope ?? false))
            Button("Save a Copy…", systemImage: "square.and.arrow.down.on.square") { model?.saveAs() }.keyboardShortcut(
                "s", modifiers: [.command, .shift]
            ).disabled(model?.file == nil)
            Button("Revert All", systemImage: "arrow.uturn.backward") { model?.revert() }.disabled(!(model?.isDirty ?? false))
        }
        CommandGroup(replacing: .importExport) {
            Button("Import Metadata…", systemImage: "square.and.arrow.down") { model?.importMetadata() }.disabled(
                model?.file == nil)
            Button("Export as JSON…", systemImage: "curlybraces") { model?.exportJSON() }.disabled(model?.file == nil)
            Button("Export XMP…", systemImage: "chevron.left.forwardslash.chevron.right") { model?.exportXMP() }.disabled(
                model?.doc.xmp == nil)
            Divider()
            Button("Show in Finder", systemImage: "folder") {
                if let u = model?.url { NSWorkspace.shared.activateFileViewerSelecting([u]) }
            }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model == nil)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(L("Undo ") + (model?.undoName ?? ""), systemImage: "arrow.uturn.backward") { model?.undo() }.keyboardShortcut(
                "z"
            ).disabled(model?.undoName == nil)
            Button(L("Redo ") + (model?.redoName ?? ""), systemImage: "arrow.uturn.forward") { model?.redo() }.keyboardShortcut(
                "z", modifiers: [.command, .shift]
            ).disabled(model?.redoName == nil)
        }
        SidebarCommands()
        CommandMenu("Go") {
            ForEach(Array(Pane.allCases.enumerated()), id: \.element) { i, p in
                let b = Button(p.title, systemImage: p.icon) {
                    model?.search = ""
                    model?.pane = p
                }
                if i < 9 { b.keyboardShortcut(KeyEquivalent(Character("\(i + 1)"))) } else { b }
            }
            .disabled(model?.file == nil)
        }
        CommandMenu("Sign") {
            Button("Sign Digitally…", systemImage: "signature") { model?.signing = SigningRequest() }.keyboardShortcut(
                "f", modifiers: [.command, .option])
            Button("Verify Signatures", systemImage: "checkmark.seal") { model?.pane = .signatures }
        }
    }

    private func connect() {
        guard Router.shared.openDocument == nil else { return }
        let open = openWindow
        let dismiss = dismissWindow
        Task { @MainActor in
            Router.shared.openDocument = { u in
                open(id: "document", value: u)
                dismiss(id: "welcome")
            }
        }
    }
}
