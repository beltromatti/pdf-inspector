import SwiftUI

struct WelcomeView: View {
    @State private var targeted = false
    @State private var recents: [URL] = []
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 22) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 104, height: 104)
                    .scaleEffect(targeted ? 1.12 : 1).rotationEffect(.degrees(targeted ? -4 : 0))
                VStack(spacing: 6) {
                    Text("PDF Inspector").font(.largeTitle.bold())
                    Text(targeted ? "Drop it right here" : "Drop a PDF or a .p7m file").foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                }
                Button {
                    Router.shared.choose()
                } label: {
                    Text("Choose a File…").padding(.horizontal, 10)
                }
                .buttonStyle(.glassProminent).controlSize(.extraLarge).keyboardShortcut(.defaultAction)
            }
            .offset(y: -14).frame(width: 400, height: 440)
            .background {
                RoundedRectangle(cornerRadius: 24).strokeBorder(.tint, style: StrokeStyle(lineWidth: 2.5, dash: [9, 7]))
                    .padding(18).opacity(targeted ? 1 : 0).scaleEffect(targeted ? 1 : 1.04)
            }
            if !recents.isEmpty {
                List(recents, id: \.self) { u in
                    Button {
                        Router.shared.open([u])
                    } label: {
                        HStack(spacing: 10) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().frame(width: 30, height: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(u.deletingPathExtension().lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Text((u.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath).font(.caption)
                                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect).padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.sidebar).scrollContentBackground(.hidden).frame(width: 280, height: 440)
                .background(.quaternary.opacity(0.4), ignoresSafeAreaEdges: .all)
            }
        }
        .containerBackground(.regularMaterial, for: .window)
        .animation(.bouncy(duration: 0.35), value: targeted)
        .dropDestination(for: URL.self) { urls, _ in
            Router.shared.open(urls)
            return !urls.isEmpty
        } isTargeted: {
            targeted = $0
        }
        // Launched by double-clicking a file: the document window is enough
        .task {
            try? await Task.sleep(for: .milliseconds(250))
            if Router.shared.hasOpened, ProcessInfo.processInfo.systemUptime - Router.launch < 3 { dismissWindow(id: "welcome") }
        }
        .onAppear {
            recents = NSDocumentController.shared.recentDocumentURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
        }
    }
}
