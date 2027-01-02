import Foundation

/// Runs a program and returns its exit code and output.
func shell(_ path: String, _ args: [String]) throws -> (code: Int32, out: String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = pipe; p.standardError = pipe
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
}

/// Where the console's card is reached: in a card reader, or inside the console over USB / Wi-Fi.
protocol Store {
    var title: String { get }
    func exists(_ rel: String) throws -> Bool
    func get(_ rel: String, to local: URL) throws
    func put(_ local: URL, to rel: String) throws
    func delete(_ rel: String) throws
}

struct CardStore: Store {
    let root: URL
    /// Set for a backup on the Mac: copies share disk space where the drive supports it.
    var clone = false
    var title: String { "SD card: \(root.path)" }
    private var fm: FileManager { .default }
    func exists(_ rel: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(rel).path) }
    func get(_ rel: String, to local: URL) throws {
        let from = root.appendingPathComponent(rel)
        if clone && clonefile(from.path, local.path, 0) == 0 { Files.unlock(local); return }
        try Files.copy(from, local)
    }
    func put(_ local: URL, to rel: String) throws {
        let dest = root.appendingPathComponent(rel), temp = dest.appendingPathExtension("new")
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Files.copy(local, temp)
        if fm.fileExists(atPath: dest.path) { try Files.remove(dest) }
        try fm.moveItem(at: temp, to: dest)
    }
    func delete(_ rel: String) throws { try Files.remove(root.appendingPathComponent(rel)) }
}

struct ADB {
    static let menuApp = "com.xugame.gameconsoleMenu"
    static let menuActivity = "com.xugame.gameconsoleMenu/com.xugame.gameconsole.activity.CheckActivity"
    /// vamanOS's EmulationStation, which replaces menuApp (debloated away) once it's installed.
    static let esApp = "com.ps202.nayamamarshe.emulationstation"
    static let cardRoot = "/storage/sdcard1"
    let path: String

    static var toolsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("JoolzArcade")
    }

    static func find() -> ADB? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let places = [toolsFolder.appendingPathComponent("platform-tools/adb").path, "/usr/local/bin/adb",
                      "/opt/homebrew/bin/adb", "\(home)/Library/Android/sdk/platform-tools/adb"]
        return places.first { FileManager.default.isExecutableFile(atPath: $0) }.map { ADB(path: $0) }
    }

    /// Downloads Google's platform-tools (which contain adb). Only runs when the user presses the button.
    static func install() async throws -> ADB {
        let url = URL(string: "https://dl.google.com/android/repository/platform-tools-latest-darwin.zip")!
        let (zip, response) = try await URLSession.shared.download(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ArcadeError("Google's download didn't work. Try again.") }
        try FileManager.default.createDirectory(at: toolsFolder, withIntermediateDirectories: true)
        _ = try shell("/usr/bin/ditto", ["-x", "-k", zip.path, toolsFolder.path])
        guard let adb = find() else { throw ArcadeError("adb wasn't in the download.") }
        return adb
    }

    func run(_ args: [String]) throws -> String {
        let r = try shell(path, args)
        guard r.code == 0 else { throw ArcadeError(r.out.isEmpty ? "adb failed." : r.out) }
        return r.out
    }

    /// Serial of the connected console, or an explanation of what is wrong. Recognises either the
    /// maker's stock menu or vamanOS's EmulationStation (which replaces it once installed).
    func console() throws -> String {
        let lines = try run(["devices"]).split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        for l in lines where l.count == 2 && l[1] == "device" {
            if try run(["-s", l[0], "shell", "pm", "path", Self.menuApp]).contains("package:") { return l[0] }
            if try run(["-s", l[0], "shell", "pm", "path", Self.esApp]).contains("package:") { return l[0] }
        }
        if lines.contains(where: { $0.count == 2 && $0[1] == "unauthorized" }) { throw ArcadeError("Tap Allow on the console's screen, then try again.") }
        throw ArcadeError("No console found. Plug it in by USB with USB debugging on, or connect over Wi-Fi.")
    }

    /// Whether the connected device is already running vamanOS (EmulationStation installed).
    func isVamanOS(_ serial: String) -> Bool { (try? run(["-s", serial, "shell", "pm", "path", Self.esApp]))?.contains("package:") ?? false }
}

struct AdbStore: Store {
    let adb: ADB
    let serial: String
    var title: String { serial.contains(":") ? "Console over Wi-Fi (\(serial))" : "Console over USB" }

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private func remote(_ rel: String) -> String { ADB.cardRoot + "/" + rel }
    func sh(_ command: String) throws -> String { try adb.run(["-s", serial, "shell", command]) }

    // Android 4.4 doesn't pass exit codes back through adb, so ask the shell to say what happened.
    func exists(_ rel: String) throws -> Bool { try sh("ls \(Self.quote(remote(rel))) >/dev/null 2>&1 && echo YES").contains("YES") }
    func get(_ rel: String, to local: URL) throws {
        try? FileManager.default.removeItem(at: local)
        _ = try adb.run(["-s", serial, "pull", remote(rel), local.path])
    }
    func put(_ local: URL, to rel: String) throws {
        let dest = remote(rel), temp = dest + ".new"
        _ = try sh("mkdir -p \(Self.quote((dest as NSString).deletingLastPathComponent))")
        _ = try adb.run(["-s", serial, "push", local.path, temp])
        let reply = try sh("mv \(Self.quote(temp)) \(Self.quote(dest)) && echo YES")
        guard reply.contains("YES") else { throw ArcadeError("The console wouldn't let us write to its card. Put the card in your Mac and use Card mode. (\(reply))") }
    }
    func delete(_ rel: String) throws {
        guard try sh("rm \(Self.quote(remote(rel))) && echo YES").contains("YES") else { throw ArcadeError("Couldn't remove \(rel) from the console.") }
    }
}
