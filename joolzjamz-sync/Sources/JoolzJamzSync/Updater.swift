import AppKit
import Foundation

/// Updates the app by itself from the GitHub releases of joolay/mac-apps (tags "joolzjamz-sync-v1.2.3").
/// It checks at launch and every 6 hours, never while a sync is running, then swaps itself and reopens.
@MainActor
final class Updater: ObservableObject {
    @Published var status = ""
    @Published var busy = false

    private static let releasesURL = URL(string: "https://api.github.com/repos/joolay/mac-apps/releases?per_page=30")!
    private static let tagPrefix = "joolzjamz-sync-v"
    private static let assetName = "JoolzJamz-Sync-universal.zip"

    var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
    private var timer: Timer?
    private var isBusy: () -> Bool = { false }

    func start(isBusy: @escaping () -> Bool) {
        self.isBusy = isBusy
        guard timer == nil else { return }
        Task { try? await Task.sleep(nanoseconds: 3_000_000_000); await check() }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in Task { @MainActor in await self?.check() } }
    }

    private struct Release: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        let tag_name: String; let draft: Bool; let prerelease: Bool; let assets: [Asset]
    }

    private static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// Checks GitHub; installs and restarts when a newer version exists. `manual` shows the answer even when up to date.
    func check(manual: Bool = false) async {
        guard !busy else { return }
        guard Bundle.main.bundlePath.hasSuffix(".app") else { if manual { status = "Updates only work in the built app." }; return }
        if isBusy() { if manual { status = "A sync is running. Updates wait until it is done." }; return }
        busy = true; defer { busy = false }
        if manual { status = "Checking for updates…" }
        do {
            var req = URLRequest(url: Self.releasesURL)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.timeoutInterval = 30
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw NSError(domain: "Updater", code: h.statusCode, userInfo: [NSLocalizedDescriptionKey: "GitHub answered \(h.statusCode)."]) }
            let releases = try JSONDecoder().decode([Release].self, from: data)
            let best = releases
                .filter { !$0.draft && !$0.prerelease && $0.tag_name.hasPrefix(Self.tagPrefix) && $0.assets.contains { $0.name == Self.assetName } }
                .max { Self.newer($1.tag_name.dropFirst(Self.tagPrefix.count).description, than: $0.tag_name.dropFirst(Self.tagPrefix.count).description) }
            guard let r = best, let asset = r.assets.first(where: { $0.name == Self.assetName }) else { if manual { status = "You have the latest version (\(current))." }; return }
            let version = String(r.tag_name.dropFirst(Self.tagPrefix.count))
            guard Self.newer(version, than: current) else { if manual { status = "You have the latest version (\(current))." }; return }
            if isBusy() { return }
            try await install(version: version, from: asset.browser_download_url)
        } catch {
            if manual { status = "Couldn't check for updates: \(error.localizedDescription)" }
        }
    }

    private func install(version: String, from url: URL) async throws {
        let target = Bundle.main.bundlePath
        let parent = (target as NSString).deletingLastPathComponent
        guard FileManager.default.isWritableFile(atPath: parent) else {
            status = "Version \(version) is available, but this app's folder isn't writable. Move the app to Applications."
            return
        }
        status = "Updating to \(version)…"
        let (zip, _) = try await URLSession.shared.download(from: url)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("jjs-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zip.path, work.path]
        try unzip.run(); unzip.waitUntilExit()
        let newApp = work.appendingPathComponent("JoolzJamz Sync.app")
        guard unzip.terminationStatus == 0, FileManager.default.fileExists(atPath: newApp.appendingPathComponent("Contents/MacOS/JoolzJamzSync").path) else {
            throw NSError(domain: "Updater", code: 2, userInfo: [NSLocalizedDescriptionKey: "The downloaded update was not a valid app."])
        }
        if isBusy() { status = ""; return }   // a sync started meanwhile: try again at the next check
        // A small helper waits for this app to quit, swaps the folders and opens the new version.
        let script = #"while kill -0 "$1" 2>/dev/null; do sleep 0.5; done; rm -rf "$2" && mv "$3" "$2" && xattr -dr com.apple.quarantine "$2" 2>/dev/null; open "$2"; rm -rf "$4""#
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/bash")
        helper.arguments = ["-c", script, "updater", String(ProcessInfo.processInfo.processIdentifier), target, newApp.path, work.path]
        helper.standardOutput = FileHandle.nullDevice; helper.standardError = FileHandle.nullDevice
        try helper.run()
        status = "Restarting on version \(version)…"
        NSApplication.shared.terminate(nil)
    }
}
