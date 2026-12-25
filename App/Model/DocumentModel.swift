import PDFCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct EditState: Equatable, Sendable {
    var doc: DocumentState
    var file: FileAttributes
}

struct Change: Identifiable, Equatable {
    var label: String
    var detail: String
    var section: Pane
    var id: String { label }
}

enum Pane: String, CaseIterable, Identifiable, Codable {
    case overview, info, dates, xmp, file, display, pages, attachments, signatures, security, privacy, history, structure
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: L("Overview")
        case .info: L("Info")
        case .dates: L("Dates")
        case .xmp: "XMP"
        case .file: L("File on Disk")
        case .display: L("Opening and Identity")
        case .pages: L("Pages")
        case .attachments: L("Attachments")
        case .signatures: L("Digital Signatures")
        case .security: L("Protection")
        case .privacy: "Privacy"
        case .history: L("Revisions")
        case .structure: L("Structure")
        }
    }
    var icon: String {
        switch self {
        case .overview: "sparkle.magnifyingglass"
        case .info: "text.page"
        case .dates: "calendar"
        case .xmp: "chevron.left.forwardslash.chevron.right"
        case .file: "internaldrive"
        case .display: "macwindow"
        case .pages: "rectangle.stack"
        case .attachments: "paperclip"
        case .signatures: "signature"
        case .security: "lock"
        case .privacy: "hand.raised"
        case .history: "clock.arrow.circlepath"
        case .structure: "point.3.connected.trianglepath.dotted"
        }
    }
    static let groups: [(title: String?, panes: [Pane])] = [
        (nil, [.overview]), (L("Metadata"), [.info, .dates, .xmp, .file]), (L("Document"), [.display, .pages, .attachments]),
        (L("Trust"), [.signatures, .security, .privacy, .history]), (L("Advanced"), [.structure]),
    ]
}

/// Preference keys shared by document windows and Settings.
enum Prefs {
    static let touchModDate = "touchModDate", keepFileDates = "keepFileDates", autoEUTrust = "autoEUTrust"
    static let tsaURL = "tsaURL", tsaUser = "tsaUser", useTSA = "useTSA", saveMode = "saveMode"
}

@MainActor @Observable
final class DocumentModel {
    enum Phase: Equatable {
        case loading
        case locked(wrong: Bool)
        case failed(String)
        case ready
    }
    enum Activity: Equatable {
        case idle
        case working(String)
        case done(String)
    }
    struct Problem: Identifiable {
        var id = UUID()
        var title: String
        var message: String
    }
    struct Confirmation: Identifiable {
        var id = UUID()
        var title: String, message: String, action: String, destructive = true
        var run: () -> Void
    }

    private(set) var url: URL
    private(set) var phase = Phase.loading
    private(set) var file: PDFFile?
    private(set) var state = EditState(doc: .empty, file: FileAttributes())
    private(set) var original = EditState(doc: .empty, file: FileAttributes())
    private(set) var changes: [Change] = []
    var isDirty: Bool { !changes.isEmpty }

    private(set) var scan: ScanReport?
    private(set) var signatures: [SignatureInfo]?
    private(set) var envelope: P7M?
    private(set) var hashes: [(name: String, value: String)]?
    private(set) var thumbnail: NSImage?
    private(set) var pdf: PDFDocument?
    private(set) var euProviders: [Data: String] = [:]
    private(set) var revocation: [Data: RevocationStatus] = [:]
    var activity = Activity.idle
    var problem: Problem?
    var confirmation: Confirmation?

    var pane: Pane? = .overview
    var search = ""
    var showPreview = false
    var signing: SigningRequest?

    private(set) var password = ""
    private var undoStack: [(name: String, state: EditState)] = []
    private var redoStack: [(name: String, state: EditState)] = []
    private var lastEdit: (key: String, at: Date)?
    private var background: Task<Void, Never>?

    init(url: URL) { self.url = url }

    var doc: DocumentState { state.doc }
    var isEnvelope: Bool { envelope != nil }
    var pageCount: Int { file?.pages.count ?? 0 }
    var pdfURL: URL {
        isEnvelope
            ? url.deletingPathExtension().pathExtension.lowercased() == "pdf"
                ? url.deletingPathExtension() : url.deletingPathExtension().appendingPathExtension("pdf") : url
    }

    // MARK: Opening

    func load(password: String? = nil) async {
        if let password { self.password = password }
        let url = url
        let pw = self.password
        let result = await Task.detached(priority: .userInitiated) { () -> Result<(PDFFile, EditState, P7M?), Error> in
            Result {
                var data = try Self.read(url)
                var env: P7M?
                if !PDFFile.isPDF(data) || url.pathExtension.lowercased() == "p7m" {
                    env = try P7M(data)
                    data = env!.content
                }
                let f = try PDFFile(data: data, password: pw)
                f.warmUp()
                return (f, EditState(doc: DocumentState(file: f), file: FileAttributes(url: url)), env)
            }
        }.value
        switch result {
        case .success(let (f, s, env)):
            file = f
            envelope = env
            original = s
            state = s
            undoStack = []
            redoStack = []
            changes = []
            withAnimation(.smooth) { phase = .ready }
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            startBackgroundWork(f)
        case .failure(PDFError.passwordRequired): phase = .locked(wrong: !pw.isEmpty)
        case .failure(let e): phase = .failed(e.localizedDescription)
        }
    }

    /// Large files are mapped from an APFS clone, which is instant and safe from outside changes.
    nonisolated private static func read(_ url: URL) throws -> Data {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 64 << 20 else { return try Data(contentsOf: url) }
        let tmp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        guard clonefile(url.path, tmp.path, 0) == 0 else { return try Data(contentsOf: url) }
        defer { unlink(tmp.path) }
        return try Data(contentsOf: tmp, options: .alwaysMapped)
    }

    private func startBackgroundWork(_ f: PDFFile) {
        background?.cancel()
        signatures = nil
        scan = nil
        hashes = nil
        let pw = password
        let src = url
        background = Task { [weak self] in
            async let sigs = Task.detached(priority: .userInitiated) { Signatures.verify(f) }.value
            async let rep = Task.detached(priority: .utility) { DocumentScanner.scan(f) }.value
            async let prev = Task.detached(priority: .userInitiated) { () -> (PDFDocument?, NSImage?) in
                let p = PDFDocument(data: f.data)
                if p?.isLocked == true { p?.unlock(withPassword: pw) }
                return (p, p?.page(at: 0)?.thumbnail(of: CGSize(width: 900, height: 900), for: .cropBox))
            }.value
            async let sums = Task.detached(priority: .utility) { () -> [(name: String, value: String)] in
                guard let d = try? Self.read(src) else { return [] }
                return [HashAlgorithm.sha256, .sha1, .md5].map { ($0.rawValue, $0.digest(d).hexString.lowercased()) }
            }.value
            let (p, t) = await prev
            guard let self, !Task.isCancelled else { return }
            withAnimation(.smooth) {
                self.pdf = p
                self.thumbnail = t
            }
            let s = await sigs
            guard !Task.isCancelled else { return }
            withAnimation(.smooth) { self.signatures = s }
            let r = await rep
            let h = await sums
            guard !Task.isCancelled else { return }
            withAnimation(.smooth) {
                self.scan = r
                self.hashes = h
            }
            if UserDefaults.standard.bool(forKey: Prefs.autoEUTrust) { await self.checkEUTrust() }
        }
    }

    // MARK: Editing

    func edit(_ name: String, key: String? = nil, _ body: (inout EditState) -> Void) {
        var s = state
        body(&s)
        guard s != state else { return }
        let merge = key != nil && key == lastEdit?.key && Date().timeIntervalSince(lastEdit!.at) < 1.5
        if !merge {
            undoStack.append((name, state))
            if undoStack.count > 200 { undoStack.removeFirst() }
        }
        lastEdit = key.map { ($0, Date()) }
        redoStack = []
        commit(s)
    }
    func editDoc(_ name: String, key: String? = nil, _ body: (inout DocumentState) -> Void) {
        edit(name, key: key) { body(&$0.doc) }
    }

    private func commit(_ s: EditState) {
        state = s
        let c = Self.diff(original, s)
        if c.isEmpty != changes.isEmpty {
            withAnimation(.bouncy(duration: 0.4)) { changes = c }
        } else if c != changes {
            changes = c
        }
        if case .done = activity { activity = .idle }
    }

    var undoName: String? { undoStack.last?.name }
    var redoName: String? { redoStack.last?.name }
    func undo() {
        guard let u = undoStack.popLast() else { return }
        redoStack.append((u.name, state))
        lastEdit = nil
        commit(u.state)
    }
    func redo() {
        guard let r = redoStack.popLast() else { return }
        undoStack.append((r.name, state))
        lastEdit = nil
        commit(r.state)
    }
    func revert() { edit(L("Revert All")) { $0 = self.original } }

    func text(_ f: DocumentState.Field) -> Binding<String> {
        Binding {
            self.doc.text(f)
        } set: { v in
            self.editDoc(f.label, key: f.rawValue) { $0.set(f, v) }
        }
    }
    func date(_ f: DocumentState.Field) -> Binding<PDFDate?> {
        Binding {
            self.doc.date(f)
        } set: { v in
            self.editDoc(f.label, key: f.rawValue) { $0.set(f, date: v) }
        }
    }
    func binding<T>(_ name: String, _ path: WritableKeyPath<EditState, T>) -> Binding<T> {
        Binding {
            self.state[keyPath: path]
        } set: { v in
            self.edit(name, key: "\(path)") { $0[keyPath: path] = v }
        }
    }

    /// Binds by identity, so it stays safe while the element is being removed.
    func item<E: Identifiable, T>(_ name: String, _ list: WritableKeyPath<DocumentState, [E]>, _ e: E, _ p: WritableKeyPath<E, T>)
        -> Binding<T>
    {
        Binding {
            (self.doc[keyPath: list].first { $0.id == e.id } ?? e)[keyPath: p]
        } set: { v in
            self.editDoc(name, key: "\(e.id)\(p)") { s in
                if let i = s[keyPath: list].firstIndex(where: { $0.id == e.id }) { s[keyPath: list][i][keyPath: p] = v }
            }
        }
    }

    private static func diff(_ a: EditState, _ b: EditState) -> [Change] {
        guard a != b else { return [] }
        var out: [Change] = []
        func add(_ l: String, _ d: String = "", _ p: Pane) { out.append(Change(label: l, detail: d, section: p)) }
        let x = a.doc
        let y = b.doc
        var covered = Set<String>()
        for f in DocumentState.Field.allCases where x.text(f) != y.text(f) {
            covered.insert(f.infoKey)
            let v = f.isDate ? y.date(f)?.date.formatted(date: .abbreviated, time: .standard) ?? "" : y.text(f)
            add(f.label, v.isEmpty ? L("Removed") : v, f.isDate ? .dates : .info)
        }
        let customA = x.info.filter { !covered.contains($0.key) }
        let customB = y.info.filter { !covered.contains($0.key) }
        if customA != customB { add(L("Info dictionary"), L("\(customB.count) other fields"), .info) }
        if x.xmp != y.xmp || x.xmpBroken != y.xmpBroken {
            let known = DocumentState.Field.allCases.map { $0.xmp.ns + $0.xmp.name } + [NS.dc + "subject"]
            let rest: (DocumentState) -> [XMPNode] = { $0.xmp?.nodes.filter { !known.contains($0.ns + $0.name) } ?? [] }
            if y.xmp == nil, y.xmpBroken == nil {
                add(L("XMP packet"), L("Removed"), .xmp)
            } else if x.xmp == nil {
                add(L("XMP packet"), L("Created"), .xmp)
            } else if rest(x) != rest(y) || covered.isEmpty {
                add(L("XMP properties"), "", .xmp)
            }
        }
        if x.catalog != y.catalog || x.viewer != y.viewer || x.markInfo != y.markInfo { add(L("Opening options"), "", .display) }
        if x.version != y.version { add(L("PDF version"), y.version, .display) }
        if x.documentID != y.documentID { add(L("Identifier"), "", .display) }
        if x.labels != y.labels { add(L("Page numbering"), L("\(y.labels.count) ranges"), .pages) }
        if x.pages != y.pages { add(L("Page geometry"), L("\(y.pages.count) pages"), .pages) }
        if x.attachments != y.attachments { add(L("Attachments"), L("\(y.attachments.count) files"), .attachments) }
        if x.objects != y.objects { add(L("PDF objects"), L("\(y.objects.count) rewritten"), .structure) }
        if x.cleanup != y.cleanup { add(L("Cleanup"), y.cleanup.map(\.label).sorted().joined(separator: ", "), .privacy) }
        if x.encryption != y.encryption, y.encryption.mode != .keep || x.encryption.mode != y.encryption.mode {
            add(L("Protection"), y.encryption.mode == .none ? L("Removed") : y.encryption.algorithm.label, .security)
        }
        if a.file != b.file { add(L("File attributes"), "", .file) }
        return out
    }

    // MARK: Saving

    var preferredMode: SaveMode { SaveMode(rawValue: UserDefaults.standard.string(forKey: Prefs.saveMode) ?? "") ?? .automatic }
    var effectiveMode: SaveMode {
        file.map { PDFSaver.effectiveMode(preferredMode, file: $0, original: original.doc, edited: state.doc) } ?? .rewrite
    }
    var isSigned: Bool { file?.hasSignatures ?? false }

    func save() {
        guard phase == .ready, activity.isIdle else { return }
        if isEnvelope {
            saveAs()
            return
        }
        guard isDirty else { return }
        if doc != original.doc {
            if isSigned, effectiveMode == .rewrite {
                confirm(
                    L("Signatures Will Be Removed"),
                    L(
                        "These changes require rewriting the file, and a signature cannot survive that. To keep the signed original, use “Save a Copy”."
                    ), L("Remove Signatures and Save")
                ) { self.write(to: self.url) }
                return
            }
            if signatures?.contains(where: { $0.certification == .noChanges }) == true {
                confirm(
                    L("Certified Document"),
                    L("The author certified this PDF and allowed no changes. Saving will break the certification."),
                    L("Save Anyway")
                ) { self.write(to: self.url) }
                return
            }
        }
        let disk = FileAttributes(url: url).modification
        if let disk, let mine = original.file.modification, abs(disk.timeIntervalSince(mine)) > 1 {
            confirm(
                L("The File Changed on Disk"),
                L("Another app modified it after you opened it. Saving will overwrite those changes."), L("Replace")
            ) { self.write(to: self.url) }
            return
        }
        write(to: url)
    }

    func saveAs() {
        guard phase == .ready, let dest = Panels.save(name: pdfURL.lastPathComponent, in: url, type: .pdf) else { return }
        write(to: dest)
    }

    private func confirm(_ t: String, _ m: String, _ a: String, _ run: @escaping () -> Void) {
        confirmation = Confirmation(title: t, message: m, action: a, run: run)
    }

    /// State to write, with the modification date refreshed when preferences ask for it.
    private var finalState: DocumentState {
        var s = state.doc
        if UserDefaults.standard.bool(forKey: Prefs.touchModDate), s.text(.modified) == original.doc.text(.modified) {
            s.set(.modified, date: .now())
            if s.xmp?[NS.xmp, "MetadataDate"] != nil { s.xmp?.set(NS.xmp, "MetadataDate", PDFDate.now().isoString) }
        }
        return s
    }

    /// Produces the final bytes and checks that they reopen with the same page count.
    private func render(_ s: DocumentState) async throws -> Data {
        guard let file else { throw PDFError.io(L("The document is not loaded.")) }
        guard s != original.doc else { return file.data }
        let o = original.doc
        let mode = preferredMode
        let pw = nextPassword(s)
        return try await Task.detached(priority: .userInitiated) {
            let d = try PDFSaver.save(file: file, original: o, edited: s, mode: mode)
            guard try PDFFile(data: d, password: pw).pages.count == file.pages.count else {
                throw PDFError.io(L("The integrity check failed. The original file was not touched."))
            }
            return d
        }.value
    }

    private func nextPassword(_ s: DocumentState) -> String {
        switch s.encryption.mode {
        case .keep: password
        case .none: ""
        case .set: s.encryption.ownerPassword.isEmpty ? s.encryption.userPassword : s.encryption.ownerPassword
        }
    }

    private func write(to dest: URL) {
        let s = finalState
        let edited = state.file
        let base = original.file
        let same = dest == url
        let pw = nextPassword(s)
        let docSame = s == original.doc
        withAnimation(.smooth) { activity = .working(L("Saving…")) }
        Task {
            do {
                let data = try await render(s)
                try await Task.detached {
                    if base.isLocked, same { try (dest as NSURL).setResourceValue(false, forKey: .isUserImmutableKey) }
                    if !(same && docSame) { try FileAttributes.replace(dest, with: data) }
                    try Self.applyAttributes(edited, base: base, to: dest, same: same)
                }.value
                password = pw
                url = dest
                await finish(L("Saved"))
            } catch { fail(L("Save Failed"), error) }
        }
    }

    /// Applies only the attributes the user changed. Everything else keeps its value on disk.
    nonisolated private static func applyAttributes(_ edited: FileAttributes, base: FileAttributes, to dest: URL, same: Bool)
        throws
    {
        let before = FileAttributes(url: dest)
        var after = edited
        if edited.lastOpened == base.lastOpened { after.lastOpened = before.lastOpened }
        if edited.modification == base.modification, !same || !UserDefaults.standard.bool(forKey: Prefs.keepFileDates) {
            after.modification = before.modification
        }
        if !same {
            if edited.creation == base.creation { after.creation = before.creation }
            after.quarantine = before.quarantine
            after.isLocked = false
        }
        try after.apply(from: before, to: dest)
    }

    private func finish(_ message: String) async {
        let keep = pane
        await load()
        pane = keep
        withAnimation(.bouncy) { activity = .done(message) }
        try? await Task.sleep(for: .seconds(1.8))
        if activity == .done(message) { withAnimation(.smooth) { activity = .idle } }
    }

    func fail(_ title: String, _ e: Error) {
        withAnimation(.smooth) { activity = .idle }
        problem = Problem(title: title, message: e.localizedDescription)
    }

    // MARK: Signatures

    func perform(_ label: String, done: String, to dest: URL, _ work: @escaping @Sendable (Data, String) async throws -> Data)
        async -> Bool
    {
        withAnimation(.smooth) { activity = .working(label) }
        do {
            if isSigned, isDirty, doc != original.doc, effectiveMode == .rewrite {
                throw PDFError.signing(
                    L("Some pending changes would remove the existing signatures. Save or undo them before continuing."))
            }
            let s = finalState
            let pw = nextPassword(s)
            let data = try await render(s)
            let edited = state.file
            let base = original.file
            let same = dest == url
            let out = try await Task.detached(priority: .userInitiated) { try await work(data, pw) }.value
            try await Task.detached {
                if base.isLocked, same { try (dest as NSURL).setResourceValue(false, forKey: .isUserImmutableKey) }
                try FileAttributes.replace(dest, with: out)
                try Self.applyAttributes(edited, base: base, to: dest, same: same)
            }.value
            password = pw
            url = dest
            await finish(done)
            return true
        } catch {
            fail(L("Operation Failed"), error)
            return false
        }
    }

    func exportP7M(options: SigningOptions, to dest: URL) async -> Bool {
        withAnimation(.smooth) { activity = .working(L("Signing…")) }
        do {
            let src = isEnvelope ? try Data(contentsOf: url) : try await render(finalState)
            try FileAttributes.replace(dest, with: try await P7M.sign(src, options: options))
            withAnimation(.bouncy) { activity = .done(L("Envelope created")) }
            NSWorkspace.shared.activateFileViewerSelecting([dest])
            return true
        } catch {
            fail(L("Signing Failed"), error)
            return false
        }
    }

    /// Goes back to the version before the last signature and leaves earlier ones intact.
    func removeLastSignature() {
        guard let file, let last = signatures?.last, file.revisions.count > 1 else { return removeSignatures() }
        let n = file.revisions.last { $0.end <= last.byteRange[1] }?.number
        guard let n, let data = file.data(ofRevision: n) else { return removeSignatures() }
        confirm(
            L("Remove the Last Signature?"),
            L("The file goes back to how it was before \(last.signerName) signed it. Everything added afterwards is deleted."),
            L("Remove Signature")
        ) {
            Task {
                do {
                    try FileAttributes.replace(self.url, with: data)
                    await self.finish(L("Signature removed"))
                } catch { self.fail(L("Operation Failed"), error) }
            }
        }
    }

    func removeSignatures() {
        guard let file else { return }
        let o = original.doc
        confirm(
            L("Remove All Signatures?"),
            L("The document is rewritten without signatures or their visible stamps. This cannot be undone."), L("Remove All")
        ) {
            Task {
                do {
                    let d = try await Task.detached { try PDFSaver.save(file: file, original: o, edited: o, mode: .rewrite) }
                        .value
                    try FileAttributes.replace(self.url, with: d)
                    await self.finish(L("Signatures removed"))
                } catch { self.fail(L("Operation Failed"), error) }
            }
        }
    }

    func trust(_ s: SignatureInfo) -> TrustStatus { s.signer.flatMap { euProviders[$0.der] }.map { .euTrusted($0) } ?? s.trust }

    func checkEUTrust() async {
        let chains = (signatures ?? []).filter { !$0.trust.isTrusted }.map(\.chain) + (envelope?.signers.map(\.chain) ?? [])
        for c in chains where !c.isEmpty && !c[0].isSelfSigned {
            if let p = try? await EUTrustList.shared.provider(for: c) { withAnimation(.smooth) { euProviders[c[0].der] = p } }
        }
    }

    func checkOnline(_ s: SignatureInfo) async {
        guard let c = s.signer else { return }
        if s.chain.count > 1 {
            let r = await Revocation.check(c, issuer: s.chain[1])
            withAnimation(.smooth) { revocation[c.der] = r }
        } else {
            revocation[c.der] = .unknown(L("Issuer not available"))
        }
        if !s.trust.isTrusted, !c.isSelfSigned {
            do {
                if let p = try await EUTrustList.shared.provider(for: s.chain) {
                    withAnimation(.smooth) { euProviders[c.der] = p }
                }
            } catch { problem = Problem(title: L("EU Trusted Lists Unreachable"), message: error.localizedDescription) }
        }
    }

    // MARK: Search

    struct Hit: Identifiable {
        var id = UUID()
        var pane: Pane
        var label: String
        var value: String
        var isPane = false
    }

    func hits(_ q: String) -> [Hit] {
        var all: [Hit] = []
        func add(_ p: Pane, _ l: String, _ v: String?) { if let v, !v.isEmpty { all.append(Hit(pane: p, label: l, value: v)) } }
        for i in doc.info {
            add(
                i.kind == .date ? .dates : .info, InfoEntry.labels[i.key] ?? i.key,
                i.kind == .date ? PDFDate(i.text)?.date.formatted(date: .long, time: .standard) : i.text)
        }
        func walk(_ n: XMPNode, _ path: String) {
            let l =
                path
                + (n.ns == NS.rdf && n.name == "li"
                    ? "" : (path.isEmpty ? "" : " › ") + (XMPSchema.property(n.ns, n.name)?.label ?? n.qualifiedName))
            if let t = n.text { add(.xmp, l, t) }
            n.children?.forEach { walk($0, l) }
        }
        doc.xmp?.nodes.forEach { walk($0, "") }
        for a in doc.attachments {
            add(
                .attachments, a.name,
                [a.desc, a.mime].filter { !$0.isEmpty }.joined(separator: " · ").nonEmptyOr(L("Attachment")))
        }
        for s in signatures ?? [] {
            add(
                .signatures, s.signerName,
                [s.reason, s.location, s.signer?.organization, s.fieldName].compactMap { $0 }.joined(separator: " · "))
        }
        for f in scan?.fonts ?? [] { add(.overview, L("Fonts"), f.name + " · " + f.type) }
        for t in state.file.tags { add(.file, L("Tags"), t) }
        for w in state.file.whereFroms { add(.file, L("Where From"), w) }
        add(.file, L("Comment"), state.file.comment)
        for h in hashes ?? [] { add(.file, h.name, h.value) }
        for i in doc.documentID { add(.display, L("Identifier"), i.hexString.lowercased()) }
        for (k, v) in doc.catalog.pairs + doc.viewer.pairs { add(.display, k, v.textValue ?? v.nameValue ?? PDFSyntax.pretty(v)) }
        add(.display, L("PDF version"), doc.version)
        for p in Pane.allCases where p.title.localizedCaseInsensitiveContains(q) {
            all.insert(Hit(pane: p, label: p.title, value: L("Section"), isPane: true), at: 0)
        }
        return all.filter {
            $0.label.localizedCaseInsensitiveContains(q) || $0.value.localizedCaseInsensitiveContains(q) || $0.isPane
        }
    }

    // MARK: Metadata transfer

    func exportJSON() {
        guard let dest = Panels.save(name: url.deletingPathExtension().lastPathComponent + ".json", in: url, type: .json) else {
            return
        }
        var info: [String: String] = [:]
        for i in doc.info { info[i.key] = i.kind == .date ? PDFDate(i.text)?.isoString ?? i.text : i.text }
        func plain(_ n: XMPNode) -> Any {
            switch n.value {
            case .simple(let s), .uri(let s): s
            case .structure(let f): Dictionary(f.map { ($0.qualifiedName, plain($0)) }, uniquingKeysWith: { a, _ in a })
            case .array(.alt, let i): Dictionary(i.map { ($0.lang ?? "", plain($0)) }, uniquingKeysWith: { a, _ in a })
            case .array(_, let i): i.map(plain)
            }
        }
        let root: [String: Any] = [
            "file": url.lastPathComponent, "version": doc.version, "pages": pageCount, "info": info,
            "xmp": Dictionary((doc.xmp?.nodes ?? []).map { ($0.qualifiedName, plain($0)) }, uniquingKeysWith: { a, _ in a }),
        ]
        do {
            try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                .write(to: dest)
        } catch { fail(L("Export Failed"), error) }
    }

    func exportXMP() {
        guard let x = doc.xmp?.xml(padding: false) ?? doc.xmpBroken,
            let dest = Panels.save(
                name: url.deletingPathExtension().lastPathComponent + ".xmp", in: url,
                type: UTType(filenameExtension: "xmp") ?? .xml)
        else { return }
        do { try Data(x.utf8).write(to: dest) } catch { fail(L("Export Failed"), error) }
    }

    func importMetadata() {
        guard
            let src = Panels.open(
                types: [.pdf, .xml, UTType(filenameExtension: "xmp") ?? .xml],
                message: L("Choose a PDF or XMP file to copy metadata from")
            ).first
        else { return }
        do {
            let d = try Data(contentsOf: src)
            if PDFFile.isPDF(d) {
                let o = DocumentState(file: try PDFFile(data: d))
                editDoc(L("Import Metadata")) {
                    $0.info = o.info
                    $0.xmp = o.xmp
                    $0.xmpBroken = o.xmpBroken
                }
            } else {
                let x = try XMPPacket(data: d)
                editDoc(L("Import XMP")) {
                    $0.xmp = x
                    $0.xmpBroken = nil
                    $0.syncInfoFromXMP()
                }
            }
        } catch { fail(L("Import Failed"), error) }
    }

    func rename(_ name: String) {
        let clean = name.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-").replacingOccurrences(
            of: ":", with: "-")
        guard !clean.isEmpty, clean != url.lastPathComponent else { return }
        let dest = url.deletingLastPathComponent().appending(path: clean)
        do {
            try FileManager.default.moveItem(at: url, to: dest)
            url = dest
        } catch { fail(L("Rename Failed"), error) }
    }
}

struct SigningRequest: Identifiable {
    var id = UUID()
    var field: SignatureField?
}

extension DocumentModel.Activity { var isIdle: Bool { if case .working = self { false } else { true } } }
extension String { func nonEmptyOr(_ s: String) -> String { isEmpty ? s : self } }

extension DocumentState { static let empty = DocumentState() }

@MainActor enum Panels {
    static func open(types: [UTType], message: String? = nil, multiple: Bool = false) -> [URL] {
        let p = NSOpenPanel()
        p.allowedContentTypes = types
        p.allowsMultipleSelection = multiple
        p.message = message
        return p.runModal() == .OK ? p.urls : []
    }
    static func save(name: String, in near: URL, type: UTType?) -> URL? {
        let p = NSSavePanel()
        p.nameFieldStringValue = name
        p.directoryURL = near.deletingLastPathComponent()
        p.isExtensionHidden = false
        if let type { p.allowedContentTypes = [type] }
        return p.runModal() == .OK ? p.url : nil
    }
}
