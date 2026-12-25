import PDFCore
import SwiftUI

struct SettingsView: View {
    @AppStorage(Prefs.saveMode) private var mode = SaveMode.automatic
    @AppStorage(Prefs.touchModDate) private var touch = false
    @AppStorage(Prefs.keepFileDates) private var keep = false
    @AppStorage(Prefs.autoEUTrust) private var eu = false
    @AppStorage(Prefs.tsaURL) private var tsa = ""
    @State private var language = AppLanguage.current
    @State private var launchLanguage = AppLanguage.current

    var body: some View {
        Form {
            Section("General") {
                Picker("Language", selection: $language) {
                    ForEach(AppLanguage.allCases) { Text(verbatim: $0.label).tag($0) }
                }
                .onChange(of: language) { language.select() }
                if language != launchLanguage {
                    LabeledContent("Relaunch to switch language") {
                        Button("Relaunch Now") { AppLanguage.relaunch() }.buttonStyle(.glass)
                    }
                }
            }
            Section("Saving") {
                Picker(selection: $mode) {
                    ForEach(SaveMode.allCases) { Text($0.label).tag($0) }
                } label: {
                    Text("Method")
                    Text("Automatic appends to signed documents and rewrites the others, erasing old values.")
                }
                Toggle(isOn: $touch) {
                    Text("Update the PDF modification date")
                    Text("When off, the file contains exactly what you see.")
                }
                Toggle(isOn: $keep) {
                    Text("Keep the file modification date")
                    Text("Finder will keep showing the previous one.")
                }
            }
            Section("Signatures") {
                Toggle(isOn: $eu) {
                    Text("Check the EU trusted lists")
                    Text("Downloads the official EU lists when you open a signed document.")
                }
                HStack {
                    TextField("Timestamp server", text: $tsa)
                    Menu("") { ForEach(TimestampServer.presets, id: \.url) { p in Button(p.name) { tsa = p.url } } }.menuStyle(
                        .borderlessButton
                    ).fixedSize()
                }
            }
        }
        .formStyle(.grouped).frame(width: 520).fixedSize(horizontal: false, vertical: true)
    }
}
