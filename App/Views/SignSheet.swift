import PDFCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct SignSheet: View {
    var model: DocumentModel
    var request: SigningRequest
    @Environment(\.dismiss) private var dismiss

    enum Format: CaseIterable {
        case pades, cades
        var label: LocalizedStringKey { self == .pades ? "Signed PDF" : ".p7m Envelope" }
    }

    @State private var credentials: [SigningCredential]?
    @State private var chosen: Data?
    @State private var format = Format.pades
    @State private var visible = true
    @State private var page = 0
    @State private var spot = CGRect(x: 0.58, y: 0.84, width: 0.36, height: 0.085)
    @AppStorage("signReason") private var reason = ""
    @AppStorage("signLocation") private var location = ""
    @AppStorage("signContact") private var contact = ""
    @State private var image: Data?
    @State private var showDate = true
    @State private var date = PDFDate.now()
    @State private var customDate = false
    @State private var hash = HashAlgorithm.sha256
    @State private var certification = 0
    @AppStorage(Prefs.useTSA) private var useTSA = false
    @AppStorage(Prefs.tsaURL) private var tsaURL = ""
    @AppStorage(Prefs.tsaUser) private var tsaUser = ""
    @State private var overwrite = false
    @State private var creating = false
    @State private var p12: Data?
    @State private var p12Password = ""
    @State private var error: String?
    @State private var busy = false

    private var credential: SigningCredential? { credentials?.first { $0.id == chosen } }
    private var fillsField: Bool { request.field != nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if format == .pades {
                    placement.frame(width: 400).background(.quaternary.opacity(0.35)).transition(
                        .move(edge: .leading).combined(with: .opacity))
                }
                options.frame(width: 440)
            }
            .frame(height: 560)
            Divider()
            HStack {
                if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).lineLimit(2) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action: go) {
                    HStack {
                        if busy { ProgressView().controlSize(.small) }
                        Text(busy ? "Signing…" : overwrite && format == .pades ? "Sign" : "Sign and Save…")
                    }
                }
                .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction).disabled(credential == nil || busy)
            }
            .controlSize(.large).padding(16)
        }
        .animation(.smooth, value: format)
        .task { await reload() }
        .sheet(isPresented: $creating) {
            NewIdentity { c in
                credentials = [c] + (credentials ?? [])
                chosen = c.id
            }
        }
        .alert(
            "Certificate Password",
            isPresented: Binding {
                p12 != nil
            } set: {
                if !$0 { p12 = nil }
            }
        ) {
            SecureField("Password", text: $p12Password)
            Button("Open", action: openP12)
            Button("Cancel", role: .cancel) {
                p12 = nil
                p12Password = ""
            }
        } message: {
            Text("The certificate stays in memory only while the app is open.")
        }
    }

    // MARK: Placement

    private var appearance: SignatureAppearance {
        var lines = [L("Digitally signed")]
        if showDate {
            lines.append(date.date.formatted(Date.FormatStyle(date: .numeric, time: .standard, timeZone: date.timeZone)))
        }
        if !reason.isEmpty { lines.append(reason) }
        if !location.isEmpty { lines.append(location) }
        return SignatureAppearance(
            page: page, rect: pdfRect, title: credential?.certificate.commonName ?? L("Your Name"), lines: lines, image: image)
    }

    private var pdfPage: PDFPage? { model.pdf?.page(at: page) }

    /// Converts normalized view coordinates to PDF user space, honoring page rotation.
    private var pdfRect: CGRect {
        guard let p = pdfPage else { return .zero }
        let b = p.bounds(for: .cropBox)
        let s = spot
        let n: CGRect =
            switch ((p.rotation % 360) + 360) % 360 {
            case 90: CGRect(x: s.minY, y: s.minX, width: s.height, height: s.width)
            case 180: CGRect(x: 1 - s.maxX, y: s.minY, width: s.width, height: s.height)
            case 270: CGRect(x: 1 - s.maxY, y: 1 - s.maxX, width: s.height, height: s.width)
            default: CGRect(x: s.minX, y: 1 - s.maxY, width: s.width, height: s.height)
            }
        return CGRect(
            x: b.minX + n.minX * b.width, y: b.minY + n.minY * b.height, width: n.width * b.width, height: n.height * b.height)
    }

    private var displaySize: CGSize {
        guard let p = pdfPage else { return CGSize(width: 595, height: 842) }
        let b = p.bounds(for: .cropBox).size
        return p.rotation % 180 == 0 ? b : CGSize(width: b.height, height: b.width)
    }

    private var placement: some View {
        VStack(spacing: 12) {
            GeometryReader { g in
                let k = min(g.size.width / displaySize.width, g.size.height / displaySize.height)
                let size = CGSize(width: displaySize.width * k, height: displaySize.height * k)
                ZStack(alignment: .topLeading) {
                    PageImage(page: pdfPage, size: size).id(page)
                    if visible, !fillsField {
                        SignatureStamp(spot: $spot, canvas: size, points: displaySize, appearance: appearance).transition(
                            .scale(scale: 0.8).combined(with: .opacity))
                    }
                }
                .frame(width: size.width, height: size.height).background(.white).clipShape(.rect(cornerRadius: 4)).shadow(
                    color: .black.opacity(0.2), radius: 12, y: 5
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Button("Previous Page", systemImage: "chevron.left") { page -= 1 }.disabled(page == 0)
                Text("Page \(page + 1) of \(model.pageCount)").monospacedDigit().contentTransition(.numericText())
                Button("Next Page", systemImage: "chevron.right") { page += 1 }.disabled(page >= model.pageCount - 1)
                if model.pageCount > 2 {
                    Button("Last Page", systemImage: "chevron.right.to.line") { page = model.pageCount - 1 }.disabled(
                        page == model.pageCount - 1)
                }
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            Text(
                fillsField
                    ? "The signature will fill the field “\(request.field?.name ?? "")”."
                    : visible
                        ? "Drag the stamp anywhere. Use the corner to resize it." : "The signature will not appear on the pages."
            ).font(.callout).foregroundStyle(.secondary)
        }
        .padding(20)
    }

    // MARK: Options

    private var options: some View {
        Form {
            Section {
                if let list = credentials {
                    if list.isEmpty {
                        Text("No certificates found. Create one or open a .p12 file.").foregroundStyle(.secondary)
                    } else {
                        Picker("Certificate", selection: $chosen) {
                            if chosen == nil { Text("Choose…").tag(Data?.none) }
                            ForEach(list) { c in
                                Text(
                                    c.certificate.commonName
                                        + (c.source == .token ? " (smart card)" : c.source == .file ? " (file)" : "")
                                ).tag(Optional(c.id))
                            }
                        }
                        if let c = credential { summary(c) }
                    }
                } else {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Looking for certificates…").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Create New…") { creating = true }
                    Button("Open .p12…") {
                        p12 = Panels.open(types: [.pkcs12], message: L("Choose a certificate with a private key")).first.flatMap {
                            try? Data(contentsOf: $0)
                        }
                    }
                }
            } header: {
                Text("Signer")
            }
            Section("Format") {
                Picker("Type", selection: $format) { ForEach(Format.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .pickerStyle(.segmented)
                if format == .pades, !model.isEnvelope {
                    Picker("Save", selection: $overwrite) {
                        Text("In a new file").tag(false)
                        Text("In this file").tag(true)
                    }
                }
            }
            if format == .pades {
                Section("Statement") {
                    HStack {
                        TextField("Reason", text: $reason, prompt: Text("Optional"))
                        Menu("") {
                            ForEach(
                                [
                                    L("Approval"), L("Read and acknowledged"), L("I am the author of this document"),
                                    L("Acceptance of terms"),
                                ], id: \.self
                            ) { r in Button(r) { reason = r } }
                        }.menuStyle(.borderlessButton).fixedSize()
                    }
                    TextField("Location", text: $location, prompt: Text("Optional"))
                    TextField("Contact", text: $contact, prompt: Text("Optional"))
                }
                if !fillsField {
                    Section("Appearance") {
                        Toggle("Show on the page", isOn: $visible.animation(.bouncy))
                        if visible {
                            Toggle("Show the date", isOn: $showDate)
                            LabeledContent("Image or handwritten signature") {
                                HStack {
                                    if image != nil { Button("Remove") { image = nil } }
                                    Button("Choose…") {
                                        image =
                                            Panels.open(types: [.image], message: L("Choose an image, ideally a transparent PNG"))
                                            .first.flatMap { try? Data(contentsOf: $0) } ?? image
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Section("Assurance") {
                Toggle(isOn: $useTSA) {
                    Text("Timestamp")
                    Text("A third party attests the time. Only a hash is sent.")
                }
                if useTSA {
                    HStack {
                        TextField("Server", text: $tsaURL)
                        Menu("") { ForEach(TimestampServer.presets, id: \.url) { p in Button(p.name) { tsaURL = p.url } } }
                            .menuStyle(.borderlessButton).fixedSize()
                    }
                    TextField("User", text: $tsaUser, prompt: Text("If required"))
                    if !tsaUser.isEmpty {
                        SecureField(
                            "Password",
                            text: Binding {
                                TSASecret.password
                            } set: {
                                TSASecret.password = $0
                            })
                    }
                }
                if format == .pades, !model.isSigned {
                    Picker("After signing", selection: $certification) {
                        Text("No restrictions").tag(0)
                        ForEach(Certification.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                }
                Picker("Hash", selection: $hash) { ForEach(HashAlgorithm.forSigning) { Text($0.rawValue).tag($0) } }
                Toggle(isOn: $customDate) {
                    Text("Custom claimed date")
                    Text("It remains your own claim. Only a timestamp counts as proof.")
                }
                if customDate {
                    DateRow(
                        title: L("Date"),
                        date: Binding {
                            date
                        } set: {
                            if let v = $0 { date = v }
                        }, allowsRemoval: false)
                }
            }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden)
        .onChange(of: customDate) { if !customDate { date = .now() } }
    }

    private func summary(_ c: SigningCredential) -> some View {
        let x = c.certificate
        let ok = x.isValid(at: Date())
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: x.isQualified ? "checkmark.seal.fill" : "person.text.rectangle").font(.title2).foregroundStyle(
                x.isQualified ? .green : .accentColor)
            VStack(alignment: .leading, spacing: 3) {
                Text(x.isSelfSigned ? "Self-signed" : "Issued by \(x.issuerName)")
                Text((ok ? L("Valid until ") : L("Expired on ")) + x.notAfter.formatted(date: .long, time: .omitted))
                    .foregroundStyle(ok ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                if !x.canSignDocuments { Text("This certificate is not meant for signing documents.").foregroundStyle(.orange) }
            }
            .font(.callout)
        }
    }

    // MARK: Actions

    private func reload() async {
        let list = await Task.detached(priority: .userInitiated) { SigningCredential.available() }.value
        credentials = list
        let now = Date()
        // Better no selection than an unsuitable certificate, such as a developer one
        chosen = list.first { $0.certificate.isValid(at: now) && $0.certificate.canSignDocuments }?.id
    }

    private func openP12() {
        guard let d = p12 else { return }
        do {
            let c = try SigningCredential.load(p12: d, password: p12Password)
            credentials = c + (credentials ?? []).filter { x in !c.contains { $0.id == x.id } }
            chosen = c.first?.id
            error = nil
        } catch { self.error = error.localizedDescription }
        p12 = nil
        p12Password = ""
    }

    private func go() {
        guard let c = credential else { return }
        var o = SigningOptions(credential: c)
        o.reason = reason
        o.location = location
        o.contact = contact
        o.hash = hash
        if !customDate { date = .now() }
        o.date = date
        o.certification = Certification(rawValue: certification)
        o.existingField = request.field?.ref.num
        if visible || fillsField { o.appearance = appearance }
        if useTSA {
            guard let u = URL(string: tsaURL), u.scheme?.hasPrefix("http") == true else {
                error = L("The timestamp server address is not valid.")
                return
            }
            o.timestamp = TimestampServer(url: u, user: tsaUser, password: TSASecret.password)
        }
        let base = model.pdfURL.deletingPathExtension().lastPathComponent
        let dest: URL?
        if format == .cades {
            dest = Panels.save(name: model.url.lastPathComponent + ".p7m", in: model.url, type: nil)
        } else if overwrite, !model.isEnvelope {
            dest = model.url
        } else {
            dest = Panels.save(name: base + "-signed.pdf", in: model.url, type: .pdf)
        }
        guard let dest else { return }
        busy = true
        error = nil
        let opts = o
        let f = format
        Task {
            let ok =
                f == .cades
                ? await model.exportP7M(options: opts, to: dest)
                : await model.perform(L("Signing…"), done: L("Signed"), to: dest) { d, pw in
                    try await Signatures.sign(d, password: pw, options: opts)
                }
            busy = false
            if ok {
                if f == .pades { model.pane = .signatures }
                dismiss()
            } else {
                error = model.problem?.message
                model.problem = nil
            }
        }
    }
}

private struct PageImage: View {
    var page: PDFPage?
    var size: CGSize
    @State private var image: NSImage?
    var body: some View {
        ZStack { if let image { Image(nsImage: image).resizable().transition(.opacity) } }
            .frame(width: size.width, height: size.height)
            .task {
                if let page {
                    let i = page.thumbnail(of: CGSize(width: 1000, height: 1400), for: .cropBox)
                    withAnimation(.easeOut(duration: 0.15)) { image = i }
                }
            }
    }
}

/// Draggable stamp that shows exactly how the signature will look.
struct SignatureStamp: View {
    @Binding var spot: CGRect
    var canvas: CGSize, points: CGSize
    var appearance: SignatureAppearance
    @State private var start: CGRect?

    var body: some View {
        let r = CGRect(
            x: spot.minX * canvas.width, y: spot.minY * canvas.height, width: spot.width * canvas.width,
            height: spot.height * canvas.height)
        let logical = CGSize(width: spot.width * points.width, height: spot.height * points.height)
        Canvas { ctx, size in
            ctx.withCGContext { cg in
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: size.width / logical.width, y: -size.height / logical.height)
                AppearanceBuilder.draw(appearance, in: cg, size: logical)
            }
        }
        .frame(width: r.width, height: r.height)
        .background(Color.accentColor.opacity(start == nil ? 0.06 : 0.14), in: .rect(cornerRadius: 4))
        .contentShape(.rect)
        .gesture(
            DragGesture(coordinateSpace: .global).onChanged { g in
                let s = start ?? spot
                start = s
                spot.origin.x = min(max(0, s.minX + g.translation.width / canvas.width), 1 - s.width)
                spot.origin.y = min(max(0, s.minY + g.translation.height / canvas.height), 1 - s.height)
            }.onEnded { _ in start = nil }
        )
        .overlay(alignment: .bottomTrailing) {
            Circle().fill(.white).stroke(Color.accentColor, lineWidth: 2).frame(width: 11, height: 11).padding(6).contentShape(
                .rect
            ).offset(x: 11, y: 11)
                .gesture(
                    DragGesture(coordinateSpace: .global).onChanged { g in
                        let s = start ?? spot
                        start = s
                        spot.size.width = min(max(0.08, s.width + g.translation.width / canvas.width), 1 - s.minX)
                        spot.size.height = min(max(0.025, s.height + g.translation.height / canvas.height), 1 - s.minY)
                    }.onEnded { _ in start = nil })
        }
        .offset(x: r.minX, y: r.minY)
        .animation(.easeOut(duration: 0.12), value: start == nil)
    }
}

struct NewIdentity: View {
    var done: (SigningCredential) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var r: Certificate.Request = {
        var r = Certificate.Request()
        r.name = NSFullUserName()
        r.country = Locale.current.region?.identifier ?? ""
        return r
    }()
    @State private var store = true
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Full name", text: $r.name)
                    TextField("Organization", text: $r.organization, prompt: Text("Optional"))
                    TextField("Email", text: $r.email, prompt: Text("Optional"))
                    TextField("Country", text: $r.country, prompt: Text(verbatim: "US"))
                    Stepper("Valid for \(r.years) \(r.years == 1 ? L("year") : L("years"))", value: $r.years, in: 1...20)
                    Picker("Key", selection: $r.useEllipticCurve) {
                        Text("3072-bit RSA").tag(false)
                        Text("P-256 elliptic curve").tag(true)
                    }
                    Toggle("Store in keychain", isOn: $store)
                } header: {
                    Text("New Certificate")
                } footer: {
                    Text(
                        "It proves the document was not altered, but it does not carry the legal weight of a qualified signature. For that you need an accredited provider."
                    ).font(.callout).foregroundStyle(.secondary)
                }
                if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
            .formStyle(.grouped).scrollContentBackground(.hidden)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    busy = true
                    let q = r
                    let s = store
                    Task {
                        do {
                            let c = try await Task.detached { try SigningCredential.create(q, store: s) }.value
                            done(c)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                        busy = false
                    }
                }
                .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction).disabled(
                    r.name.trimmingCharacters(in: .whitespaces).isEmpty || busy)
            }
            .controlSize(.large).padding(16)
        }
        .frame(width: 440, height: 470)
    }
}
