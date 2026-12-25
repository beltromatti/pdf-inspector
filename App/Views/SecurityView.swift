import PDFCore
import SwiftUI

struct SecurityView: View {
    var model: DocumentModel
    private static let permissions: [(PDFPermissions, String, String)] = [
        (.print, L("Print"), "printer"), (.printHighQuality, L("Print in high quality"), "printer.filled.and.paper"),
        (.copy, L("Copy text and images"), "doc.on.doc"),
        (.accessibility, L("Read with assistive technology"), "accessibility"), (.modify, L("Modify content"), "pencil"),
        (.assemble, L("Rearrange pages"), "rectangle.stack"),
        (.annotate, L("Add comments"), "text.bubble"), (.fillForms, L("Fill in forms"), "rectangle.and.pencil.and.ellipsis"),
    ]

    var body: some View {
        let e = model.doc.encryption
        let f = model.file
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: f?.isEncrypted == true ? "lock.fill" : "lock.open").font(.largeTitle).foregroundStyle(
                        f?.isEncrypted == true ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)
                    ).frame(width: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            f?.isEncrypted == true
                                ? "Protected with \(f?.encryptionAlgorithm?.label ?? L("encryption"))" : "Not protected"
                        ).font(.headline)
                        Text(
                            f?.isEncrypted == true
                                ? (f?.openedAsOwner == true
                                    ? "Opened with owner rights." : "Opened as a user, with the limits listed below.")
                                : "Anyone can open and modify this document."
                        ).foregroundStyle(.secondary)
                    }
                }
                Picker("On next save", selection: model.binding(L("Protection"), \.doc.encryption.mode)) {
                    Text("Leave as is").tag(EncryptionState.Mode.keep)
                    if f?.isEncrypted == true { Text("Remove protection").tag(EncryptionState.Mode.none) }
                    Text(f?.isEncrypted == true ? "Change password and permissions" : "Protect with a password").tag(
                        EncryptionState.Mode.set)
                }
            }
            if e.mode == .set {
                Section {
                    PasswordField(title: L("Password to open"), text: model.binding("Password", \.doc.encryption.userPassword))
                    PasswordField(title: L("Owner password"), text: model.binding("Password", \.doc.encryption.ownerPassword))
                    Picker("Encryption", selection: model.binding(L("Encryption"), \.doc.encryption.algorithm)) {
                        ForEach(EncryptionAlgorithm.allCases.reversed()) {
                            Text($0.label + ($0.isWeak ? L(" (outdated)") : "")).tag($0)
                        }
                    }
                    if e.algorithm == .aes256 || e.algorithm == .aes128 {
                        Toggle(isOn: model.binding(L("Metadata Encryption"), \.doc.encryption.encryptMetadata)) {
                            Text("Encrypt metadata too")
                            Text("When off, search engines can still read the XMP title and author.")
                        }
                    }
                } header: {
                    Text("Password")
                } footer: {
                    Text(
                        e.userPassword.isEmpty
                            ? "Without a password to open, anyone can read the file. Permissions are only a request to PDF readers."
                            : "If you forget the password, the content cannot be recovered."
                    ).font(.callout).foregroundStyle(.secondary)
                }
            }
            Section(e.mode == .set ? "What Non-Owners Can Do" : "Current Permissions") {
                ForEach(Self.permissions, id: \.1) { p, l, i in
                    let on = e.mode == .set ? e.permissions.contains(p) : f?.permissions?.contains(p) ?? true
                    if e.mode == .set {
                        Toggle(
                            isOn: Binding {
                                on
                            } set: { v in
                                model.editDoc(L("Permissions")) {
                                    if v { $0.encryption.permissions.insert(p) } else { $0.encryption.permissions.remove(p) }
                                }
                            }
                        ) { Label(l, systemImage: i) }
                    } else {
                        LabeledContent {
                            Image(systemName: on ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(
                                on ? .green : .red)
                        } label: {
                            Label(l, systemImage: i)
                        }
                    }
                }
            }
        }
        .paneForm()
        .animation(.smooth, value: e.mode)
    }
}

struct PasswordField: View {
    var title: String
    @Binding var text: String
    @State private var show = false
    var body: some View {
        HStack {
            if show {
                TextField(title, text: $text, prompt: Text("None"))
            } else {
                SecureField(title, text: $text, prompt: Text("None"))
            }
            Button("Show", systemImage: show ? "eye.slash" : "eye") { show.toggle() }.labelStyle(.iconOnly).buttonStyle(
                .borderless
            ).contentTransition(.symbolEffect(.replace))
            Button("Generate", systemImage: "wand.and.sparkles") {
                text = Self.generate()
                show = true
            }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Generate a strong password")
        }
    }
    static func generate() -> String {
        let a = Array("abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return (0..<4).map { _ in String((0..<5).map { _ in a.randomElement()! }) }.joined(separator: "-")
    }
}
