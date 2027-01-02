import SwiftUI

enum CrashReports {
    static func latest() -> URL? {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("JoolzArcade") }
            .max { date($0) < date($1) }
    }
    private static func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
    static func copyLatest() {
        guard let url = latest(), let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    /// After a crash, offers once to copy the report.
    @MainActor static func offer() {
        guard let url = latest(), UserDefaults.standard.string(forKey: "seenCrash") != url.lastPathComponent else { return }
        UserDefaults.standard.set(url.lastPathComponent, forKey: "seenCrash")
        let alert = NSAlert()
        alert.messageText = "JoolzArcade closed unexpectedly last time"
        alert.informativeText = "Copy the crash report and paste it into your chat with Claude."
        alert.addButton(withTitle: "Copy report"); alert.addButton(withTitle: "Not now")
        if alert.runModal() == .alertFirstButtonReturn { copyLatest() }
    }
}

@main
struct JoolzArcadeApp: App {
    @StateObject private var model = Model()
    @StateObject private var updater = Updater()

    init() {
        if CommandLine.arguments.contains("--selftest") { SelfTest.run() }
        if CommandLine.arguments.contains("--firmwaretest") { SelfTest.firmware() }
        if let i = CommandLine.arguments.firstIndex(of: "--wifitest") { SelfTest.wifi(Array(CommandLine.arguments.dropFirst(i + 1))) }
        if CommandLine.arguments.contains("--uitest") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 75) { print("error: the Games screen never appeared"); exit(2) }
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .environmentObject(updater)
                .onAppear {
                    if CommandLine.arguments.contains("--uitest") { model.openDemo(); return }
                    updater.start(isBusy: { model.busy || model.pending > 0 })
                    CrashReports.offer()
                    model.startUp()
                    model.watchForConsole()
                }
        }
    }
}
