import AppKit

/// Interface language. English is the default on every Mac, whatever the system language.
/// The choice is stored in `AppleLanguages`, the same key macOS uses for per-app languages.
enum AppLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case italian = "it"
    case system

    var id: String { rawValue }

    /// Language names stay in their own language so anyone can find theirs.
    var label: String {
        switch self {
        case .english: "English"
        case .italian: "Italiano"
        case .system: L("Same as macOS")
        }
    }

    private static let key = "AppleLanguages", followsSystem = "followsSystemLanguage"
    private static var domain: [String: Any] {
        UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
    }

    static var current: AppLanguage {
        guard let code = (domain[key] as? [String])?.first else { return .system }
        return code.hasPrefix("it") ? .italian : .english
    }

    /// Call before the app starts, while the bundle has not picked its language yet.
    static func applyDefault() {
        guard domain[key] == nil, !UserDefaults.standard.bool(forKey: followsSystem) else { return }
        UserDefaults.standard.set([english.rawValue], forKey: key)
    }

    func select() {
        UserDefaults.standard.set(self == .system, forKey: Self.followsSystem)
        if self == .system {
            UserDefaults.standard.removeObject(forKey: Self.key)
        } else {
            UserDefaults.standard.set([rawValue], forKey: Self.key)
        }
    }

    /// Quits, going through the usual unsaved changes prompt, and opens the app again.
    @MainActor static func relaunch() {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c", "for i in $(seq 100); do kill -0 $1 2>/dev/null || exec open \"$2\"; sleep 0.1; done",
            "relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath,
        ]
        try? helper.run()
        NSApp.terminate(nil)
    }
}
