import PDFCore
import SwiftUI

struct Verdict {
    var icon: String, tint: Color, title: String, detail: String

    init(integrity: Integrity, trust: TrustStatus, sound: Bool = true, broken: Bool = false) {
        switch integrity {
        case .modified:
            (icon, tint, title, detail) = (
                "xmark.seal.fill", .red, L("Document altered"), L("The content does not match what was signed.")
            )
        case .invalidSignature:
            (icon, tint, title, detail) = (
                "xmark.seal.fill", .red, L("Invalid signature"), L("This signature was not made with this certificate.")
            )
        case .unsupported(let w): (icon, tint, title, detail) = ("questionmark.diamond.fill", .orange, L("Cannot be verified"), w)
        case .valid where broken:
            (icon, tint, title, detail) = (
                "xmark.seal.fill", .red, L("Abnormal coverage"),
                L("The signature does not protect the whole content. This may be tampering.")
            )
        case .valid where !sound:
            (icon, tint, title, detail) = (
                "exclamationmark.triangle.fill", .red, L("Content changed after signing"),
                L("The signed version is intact, but the pages were changed afterwards.")
            )
        case .valid:
            switch trust {
            case .trusted:
                (icon, tint, title, detail) = (
                    "checkmark.seal.fill", .green, L("Valid"), L("The document is intact and macOS verified the identity.")
                )
            case .euTrusted(let p):
                (icon, tint, title, detail) = (
                    "checkmark.seal.fill", .green, L("Valid"), L("Authority listed in the EU trusted lists: \(p).")
                )
            case .selfSigned:
                (icon, tint, title, detail) = (
                    "checkmark.seal", .blue, L("Intact, identity not certified"),
                    L("The certificate is self-signed. No authority vouches for its owner.")
                )
            case .expired:
                (icon, tint, title, detail) = (
                    "exclamationmark.triangle.fill", .orange, L("Intact, certificate expired"),
                    L("The certificate was not valid at signing time.")
                )
            case .untrusted(let w):
                (icon, tint, title, detail) = ("checkmark.seal", .orange, L("Intact, authority unconfirmed"), w + ".")
            }
        }
    }
    init(_ s: SignatureInfo, _ t: TrustStatus) {
        self.init(integrity: s.integrity, trust: t, sound: s.isSound, broken: s.coverage == .broken)
    }
}

struct SignaturesView: View {
    var model: DocumentModel

    var body: some View {
        Group {
            if let sigs = model.signatures {
                let empty = model.file?.emptySignatureFields ?? []
                if sigs.isEmpty, model.envelope == nil, empty.isEmpty {
                    none
                } else {
                    ScrollView {
                        VStack(spacing: 16) {
                            if let e = model.envelope { envelope(e) }
                            ForEach(sigs) { SignatureCard(model: model, sig: $0) }
                            if !empty.isEmpty { fields(empty) }
                        }
                        .padding(24).frame(maxWidth: 860).frame(maxWidth: .infinity)
                    }
                }
            } else {
                ProgressView("Verifying…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Menu("Actions", systemImage: "ellipsis") {
                    Button("Apply Timestamp…", systemImage: "clock.badge.checkmark") { timestamp() }
                    Button("Add Long-Term Validation", systemImage: "calendar.badge.shield.half.filled") { ltv() }.disabled(
                        model.signatures?.isEmpty ?? true)
                    Divider()
                    Button("Remove Last Signature…", systemImage: "arrow.uturn.backward") { model.removeLastSignature() }
                        .disabled(model.signatures?.isEmpty ?? true)
                    Button("Remove All Signatures…", systemImage: "trash", role: .destructive) { model.removeSignatures() }
                        .disabled(model.signatures?.isEmpty ?? true)
                }
            }
        }
    }

    private var none: some View {
        ContentUnavailableView {
            Label("No Signatures", systemImage: "signature")
        } description: {
            Text(
                "Sign with a certificate from your keychain, a smart card or a .p12 file. If you do not have one, you can create it here."
            )
        } actions: {
            Button("Sign Digitally…") { model.signing = SigningRequest() }.buttonStyle(.glassProminent).controlSize(.large)
        }
    }

    private func fields(_ f: [SignatureField]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Fields Waiting for a Signature").font(.headline)
            ForEach(f, id: \.ref) { x in
                HStack {
                    Image(systemName: "rectangle.dashed").foregroundStyle(.secondary)
                    Text(x.name.nonEmptyOr(L("Signature field")))
                    Spacer()
                    Button("Sign Here…") { model.signing = SigningRequest(field: x) }.buttonStyle(.glass)
                }
            }
        }
        .padding(18).background(.background.secondary, in: .rect(cornerRadius: 20))
    }

    private func envelope(_ e: P7M) -> some View {
        ForEach(e.signers) { s in
            let t = s.certificate.flatMap { model.euProviders[$0.der] }.map { TrustStatus.euTrusted($0) } ?? s.trust
            let v = Verdict(integrity: s.integrity, trust: t)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Image(systemName: v.icon).font(.system(size: 34)).foregroundStyle(v.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.certificate?.commonName ?? L("Unknown signer")).font(.title3.bold())
                        Text(L("P7M envelope · ") + v.title).foregroundStyle(v.tint)
                    }
                    Spacer()
                    if !t.isTrusted, s.integrity == .valid, s.certificate?.isSelfSigned == false {
                        Button("Verify Online") { Task { await model.checkEUTrust() } }.buttonStyle(.glass)
                    }
                }
                Text(v.detail).font(.callout).foregroundStyle(.secondary)
                Divider()
                Facts(rows: [
                    (L("Date"), s.date?.formatted(date: .long, time: .standard)), (L("Tax code"), s.certificate?.fiscalCode),
                    (L("Issued by"), s.certificate.flatMap { $0.isSelfSigned ? nil : $0.issuerName }),
                    (L("Algorithm"), s.algorithm),
                ])
                if !s.chain.isEmpty { ChainView(chain: s.chain) }
            }
            .padding(20).background(.background.secondary, in: .rect(cornerRadius: 20))
        }
    }

    private func timestamp() {
        guard let u = URL(string: UserDefaults.standard.string(forKey: Prefs.tsaURL) ?? "") else { return }
        let s = TimestampServer(
            url: u, user: UserDefaults.standard.string(forKey: Prefs.tsaUser) ?? "", password: TSASecret.password)
        let base = model.url.deletingPathExtension().lastPathComponent
        guard let dest = Panels.save(name: base + "-timestamped.pdf", in: model.url, type: .pdf) else { return }
        Task {
            _ = await model.perform(L("Timestamping…"), done: L("Timestamp applied"), to: dest) { d, pw in
                try await Signatures.timestamp(d, password: pw, server: s)
            }
        }
    }
    private func ltv() {
        Task {
            _ = await model.perform(L("Collecting validity evidence…"), done: L("Validation added"), to: model.url) { d, pw in
                try await Revocation.addLTV(d, password: pw).data
            }
        }
    }
}

/// Timestamp server password, kept in memory only.
@MainActor enum TSASecret { static var password = "" }

struct Facts: View {
    var rows: [(String, String?)]
    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 7) {
            ForEach(rows.filter { !($0.1 ?? "").isEmpty }, id: \.0) { r in
                GridRow {
                    Text(r.0).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Text(r.1!).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

struct SignatureCard: View {
    var model: DocumentModel
    var sig: SignatureInfo
    @State private var open = false
    @State private var checking = false

    var body: some View {
        let t = model.trust(sig)
        let v = Verdict(sig, t)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: sig.isTimestamp && sig.isSound ? "clock.badge.checkmark.fill" : v.icon).font(.system(size: 34))
                    .foregroundStyle(v.tint).symbolRenderingMode(.hierarchical)
                VStack(alignment: .leading, spacing: 2) {
                    Text(sig.isTimestamp ? L("Timestamp") : sig.signerName).font(.title3.bold())
                    Text(v.title).foregroundStyle(v.tint)
                }
                Spacer()
                if let d = sig.bestDate {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(d.formatted(date: .abbreviated, time: .shortened))
                        Text(sig.timestamp != nil ? "attested" : "claimed").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text(v.detail).font(.callout).foregroundStyle(.secondary)
            FlowLayout {
                if let c = sig.certification { Chip(text: L("Certified: \(c.label.lowercased())"), icon: "rosette", tint: .blue) }
                if sig.signer?.isQualified == true {
                    Chip(
                        text: sig.signer?.isSeal == true ? L("Qualified seal") : L("eIDAS qualified signature"),
                        icon: "building.columns", tint: .green)
                }
                if sig.isPAdES, !sig.isTimestamp { Chip(text: "PAdES", icon: "checkmark.shield") }
                if sig.timestamp != nil, !sig.isTimestamp {
                    Chip(
                        text: L("Timestamp"), icon: "clock.badge.checkmark",
                        tint: sig.timestamp?.integrity == .valid ? .green : .red)
                }
                if sig.hasLTV { Chip(text: L("Long-term validity"), icon: "calendar.badge.checkmark", tint: .green) }
                if sig.hash?.isWeak == true {
                    Chip(text: L("Outdated \(sig.hash!.rawValue)"), icon: "exclamationmark.triangle", tint: .orange)
                }
                if let r = sig.signer.flatMap({ model.revocation[$0.der] }) { revocation(r) }
            }
            coverage
            Divider()
            Facts(rows: [
                (L("Reason"), sig.reason), (L("Location"), sig.location), (L("Contact"), sig.contact),
                (L("Organization"), sig.signer?.organization), (L("Tax code"), sig.signer?.fiscalCode),
                (L("Issued by"), sig.signer.flatMap { $0.isSelfSigned ? nil : $0.issuerName }),
                (
                    L("Field"),
                    sig.fieldName + (sig.page.map { L(" · page \($0 + 1)") } ?? "")
                        + (sig.rect.width < 1 ? L(" · invisible") : "")
                ),
            ])
            if open {
                Facts(rows: [
                    (L("Algorithm"), sig.algorithm), (L("Format"), sig.subFilter), (L("Application"), sig.application),
                    (
                        L("Timestamp"),
                        sig.isTimestamp
                            ? nil
                            : sig.timestamp.map {
                                "\($0.authority?.commonName ?? "TSA") · \($0.date.formatted(date: .long, time: .standard))"
                            }
                    ), (L("Byte range"), sig.byteRange.map(String.init).joined(separator: " ")),
                ])
                if !sig.chain.isEmpty { ChainView(chain: sig.chain) }
            }
            HStack {
                Button(open ? "Fewer Details" : "Certificate and Details", systemImage: open ? "chevron.up" : "chevron.down") {
                    withAnimation(.smooth) { open.toggle() }
                }.buttonStyle(.borderless)
                Spacer()
                if sig.signer?.isSelfSigned == false {
                    Button {
                        checking = true
                        Task {
                            await model.checkOnline(sig)
                            checking = false
                        }
                    } label: {
                        if checking { ProgressView().controlSize(.small) } else { Text("Verify Online") }
                    }
                    .buttonStyle(.glass).help("Check revocation and the EU trusted lists").disabled(checking)
                }
                Menu("Export", systemImage: "square.and.arrow.up") {
                    if case .revision(let n) = sig.coverage {
                        Button("Signed Version (PDF)…") { export(model.file?.data(ofRevision: n), "-signed-version.pdf") }
                    }
                    if let c = sig.signer { Button("Certificate (PEM)…") { export(Data(c.pem.utf8), "-certificate.pem") } }
                    Button("Signature (P7S)…") { export(sig.contents, ".p7s") }
                }
                .menuStyle(.button).buttonStyle(.glass).fixedSize()
            }
        }
        .padding(20).background(.background.secondary, in: .rect(cornerRadius: 20))
    }

    private func revocation(_ r: RevocationStatus) -> Chip {
        switch r {
        case .good(let s): Chip(text: L("Not revoked (\(s))"), icon: "checkmark.circle", tint: .green)
        case .revoked(let d):
            Chip(
                text: L("Revoked") + (d.map { L(" on \($0.formatted(date: .abbreviated, time: .omitted))") } ?? ""),
                icon: "xmark.octagon", tint: .red)
        case .unknown(let w): Chip(text: w, icon: "questionmark.circle", tint: .orange)
        }
    }

    /// Shows how much of the file the signature protects.
    @ViewBuilder private var coverage: some View {
        if sig.byteRange.count == 4, let total = model.file?.data.count, total > 0 {
            let end = CGFloat(sig.byteRange[2] + sig.byteRange[3]) / CGFloat(total)
            VStack(alignment: .leading, spacing: 7) {
                GeometryReader { g in
                    HStack(spacing: 2) {
                        Capsule().fill(Color.green.gradient).frame(
                            width: max(6, g.size.width * min(1, end) - (end < 0.999 ? 2 : 0)))
                        if end < 0.999 { Capsule().fill(sig.isSound ? Color.secondary.opacity(0.35) : Color.red.opacity(0.7)) }
                    }
                }
                .frame(height: 6)
                if sig.changesAfter.isEmpty {
                    Text("Covers the whole document").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Added after signing: \(sig.changesAfter.map(\.label).joined(separator: ", "))").font(.callout)
                        .foregroundStyle(sig.isSound ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                }
            }
        }
    }

    private func export(_ d: Data?, _ suffix: String) {
        guard let d,
            let u = Panels.save(name: model.url.deletingPathExtension().lastPathComponent + suffix, in: model.url, type: nil)
        else { return }
        do { try d.write(to: u) } catch { model.fail(L("Export Failed"), error) }
    }
}

struct ChainView: View {
    var chain: [Certificate]
    @State private var selected: Certificate?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Certificate chain").font(.callout).foregroundStyle(.secondary)
            ForEach(Array(chain.reversed().enumerated()), id: \.element) { i, c in
                Button {
                    selected = c
                } label: {
                    HStack(spacing: 8) {
                        if i > 0 {
                            Image(systemName: "arrow.turn.down.right").foregroundStyle(.tertiary).padding(
                                .leading, CGFloat(i - 1) * 18)
                        }
                        Image(systemName: c.isCA ? "building.columns" : "person.text.rectangle").foregroundStyle(.tint)
                        Text(c.commonName)
                        Text("until \(c.notAfter.formatted(date: .abbreviated, time: .omitted))").foregroundStyle(.secondary)
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .popover(
                    isPresented: Binding {
                        selected == c
                    } set: {
                        if !$0 { selected = nil }
                    }
                ) { CertificateDetail(cert: c) }
            }
        }
    }
}

struct CertificateDetail: View {
    var cert: Certificate
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(cert.commonName).font(.headline)
                Facts(rows: cert.subject.map { ($0.label, $0.value) })
                Divider()
                Facts(rows: [
                    (L("Issuer"), cert.issuer.map(\.value).joined(separator: ", ")),
                    (L("Valid from"), cert.notBefore.formatted(date: .long, time: .standard)),
                    (L("Valid until"), cert.notAfter.formatted(date: .long, time: .standard)),
                    (L("Serial number"), cert.serial), (L("Key"), cert.keyDescription),
                    (L("Signed with"), cert.signatureAlgorithm), (L("Key usage"), cert.keyUsage.joined(separator: ", ")),
                    (L("Extended usage"), cert.extendedUsage.joined(separator: ", ")),
                    ("Email", cert.emails.joined(separator: ", ")),
                    (L("Secure device"), cert.usesSecureDevice ? L("Yes (QSCD)") : nil),
                    (L("Policies"), cert.policies.joined(separator: ", ")), ("SHA-256", cert.sha256.hexString.lowercased()),
                ])
            }
            .font(.callout).padding(18)
        }
        .frame(width: 460, height: 400)
    }
}
