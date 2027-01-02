import Foundation

/// Drives the official, open-source vamanOS installer (github.com/NayamAmarshe/vamanos-r36s-ps202,
/// AGPLv3) for the one device it supports: the R36S PS202 clone, build PS202_00001. The installer
/// itself backs up the boot area, verifies every write by reading it back, and pauses for a typed
/// confirmation before changing anything. This file never skips, fakes, or pre-computes that
/// confirmation — it only relays the console's own prompt to whoever is using JoolzArcade, and only
/// types back what they actually approved.
enum VamanOS {
    static let repo = "NayamAmarshe/vamanos-r36s-ps202"

    private static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("JoolzArcade")
    }
    static var bundle: URL { support.appendingPathComponent("vamanos") }
    static var script: URL { bundle.appendingPathComponent("vamanos_installer.py") }
    private static var readyMarker: URL { bundle.appendingPathComponent("joolzarcade-ready") }

    static func python() -> String? {
        ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Cheap, read-only check with no download: is this console the one model vamanOS supports?
    static func compatible(_ adb: ADB, _ serial: String) -> (ok: Bool, model: String, build: String) {
        let model = (try? adb.run(["-s", serial, "shell", "getprop", "ro.product.model"]))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
        let build = (try? adb.run(["-s", serial, "shell", "getprop", "ro.build.display.id"]))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
        return (model == "PS202" && build == "PS202_00001", model, build)
    }

    // MARK: Per-device "vamanOS is installed" marker, kept beside the console's other backups.

    private static func marker(_ tag: String, in library: URL) -> URL { library.appendingPathComponent("vamanOS-\(tag)-installed.json") }
    static func installed(_ tag: String, in library: URL) -> Bool { FileManager.default.fileExists(atPath: marker(tag, in: library).path) }
    static func markInstalled(_ tag: String, in library: URL) {
        try? FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try? Data("{\"installed\":true}".utf8).write(to: marker(tag, in: library))
    }
    static func clearInstalled(_ tag: String, in library: URL) { try? FileManager.default.removeItem(at: marker(tag, in: library)) }

    // MARK: Fetching the installer once

    /// Downloads the newest tagged source, then has the installer's own `assemble` step build the
    /// self-contained bundle it expects to run from (it only copies already-local files; no network).
    static func setUp(adb: String, say: @escaping (String) -> Void) async throws {
        if FileManager.default.fileExists(atPath: readyMarker.path) { return }
        say("Downloading vamanOS (by Nayam Amarshe)…")
        struct Release: Decodable { let tag_name: String }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        if let token = ProcessInfo.processInfo.environment["GITHUB_TOKEN"] { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, reply) = try await URLSession.shared.data(for: request)
        guard (reply as? HTTPURLResponse)?.statusCode == 200 else { throw ArcadeError("GitHub didn't say what the newest vamanOS is. Try again later.") }
        let tag = try JSONDecoder().decode(Release.self, from: data).tag_name
        let (zip, response) = try await URLSession.shared.download(from: URL(string: "https://codeload.github.com/\(repo)/zip/refs/tags/\(tag)")!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ArcadeError("vamanOS didn't download. Try again.") }

        let fm = FileManager.default
        let checkout = support.appendingPathComponent("vamanos-checkout")
        try? fm.removeItem(at: checkout)
        try fm.createDirectory(at: checkout, withIntermediateDirectories: true)
        guard try shell("/usr/bin/ditto", ["-x", "-k", zip.path, checkout.path]).code == 0 else { throw ArcadeError("vamanOS didn't unpack.") }
        guard let inner = try fm.contentsOfDirectory(at: checkout, includingPropertiesForKeys: nil)
            .first(where: { fm.fileExists(atPath: $0.appendingPathComponent("vamanos_installer.py").path) }) else {
            throw ArcadeError("The vamanOS download didn't have its installer inside.")
        }
        guard let python = python() else { throw ArcadeError("Python 3 isn't installed on this Mac. Install it from python.org, then try again.") }

        say("Putting vamanOS together (this only touches the downloaded copy)…")
        let assembled = checkout.appendingPathComponent("vamanOS-bundle.zip")
        // The installer looks for a device even to assemble (so its confirmation token can
        // include the serial later); point it at our own adb so it doesn't fail looking for a
        // bare "adb" on PATH.
        let r = try shell(python, [inner.appendingPathComponent("vamanos_installer.py").path, "--adb", adb, "assemble", "--output", assembled.path])
        guard r.code == 0, fm.fileExists(atPath: assembled.path) else { throw ArcadeError("vamanOS couldn't be put together: \(r.out.suffix(600))") }

        try? fm.removeItem(at: bundle)
        try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
        guard try shell("/usr/bin/ditto", ["-x", "-k", assembled.path, bundle.path]).code == 0 else { throw ArcadeError("The assembled vamanOS didn't unpack.") }
        guard fm.fileExists(atPath: script.path) else { throw ArcadeError("vamanOS was assembled but its installer script wasn't inside.") }
        try? fm.removeItem(at: checkout)
        try Data().write(to: readyMarker)
    }

    // MARK: Running one step

    /// Runs one installer subcommand (doctor / install / verify / restore-boot), streaming its log.
    /// When the installer pauses for its own typed confirmation, `onPrompt` is handed exactly the
    /// token it printed and must say whether to go ahead; only that choice, or "abort" if declined
    /// or the job is stopped, is ever typed back.
    static func run(_ args: [String], adb: String, serial: String, python: String,
                    onPrompt: @escaping (String) -> Bool,
                    say: @escaping (String) -> Void, stop: @escaping () -> Bool) throws -> String {
        let p = Process(), input = Pipe()
        p.executableURL = URL(fileURLWithPath: python)
        p.arguments = [script.path, "--adb", adb, "--serial", serial] + args
        p.currentDirectoryURL = bundle
        p.standardInput = input
        let out = bundle.appendingPathComponent("vamanos-log.txt")
        try? FileManager.default.removeItem(at: out)
        try Data().write(to: out)
        let write = try FileHandle(forWritingTo: out)
        p.standardOutput = write; p.standardError = write
        let read = try FileHandle(forReadingFrom: out)
        var text = "", answered = false
        var lastChangeLength = 0, lastChangeAt = Date()
        try p.run()
        defer { if p.isRunning { p.terminate() }; try? input.fileHandleForWriting.close() }
        while true {
            let running = p.isRunning
            text += String(decoding: (try read.readToEnd()) ?? Data(), as: UTF8.self)
            say(String(text.suffix(4000)))
            if text.utf8.count != lastChangeLength { lastChangeLength = text.utf8.count; lastChangeAt = Date() }
            if !answered, text.hasSuffix("> "), let token = Self.token(in: text) {
                answered = true
                let approved = onPrompt(token)
                input.fileHandleForWriting.write(Data("\(approved ? token : "abort")\n".utf8))
                lastChangeAt = Date() // the wait for a tap can take a while on its own; don't count that against it
            }
            if !running { break }
            // vamanOS (or the adb it drives) can occasionally hang after the reboot it does mid-install,
            // with nothing printed and the process never exiting. If the console shows the new OS despite
            // this, the real work already happened; only our own tracking of it is stuck.
            if running, Date().timeIntervalSince(lastChangeAt) > 480 {
                p.terminate()
                throw ArcadeError("vamanOS stopped responding (no change for 8 minutes) after:\n\(text.suffix(400))\nIf the console already shows the new OS, the install likely finished anyway — check it, then try again only if it didn't.")
            }
            if stop() {
                p.terminate()
                if !answered { input.fileHandleForWriting.write(Data("abort\n".utf8)) }
                throw ArcadeError("Stopped.")
            }
            Thread.sleep(forTimeInterval: 0.4)
        }
        guard p.terminationStatus == 0 else { throw ArcadeError(String(text.suffix(800))) }
        return text
    }

    /// Pulls the exact confirmation token (e.g. "INSTALL-ABCD1234") out of the installer's own prompt line.
    private static func token(in text: String) -> String? {
        guard let r = text.range(of: #"Type (\S+) to \S"#, options: .regularExpression) else { return nil }
        return text[r].split(separator: " ").dropFirst().first.map(String.init)
    }
}

/// Hands one answer across from the main actor, which shows the installer's prompt and waits for a
/// tap, to the background thread that is blocked inside the installer's own confirmation step.
final class ConfirmGate: @unchecked Sendable {
    private let sema = DispatchSemaphore(value: 0)
    private var answer = false
    func wait() -> Bool { sema.wait(); return answer }
    func send(_ value: Bool) { answer = value; sema.signal() }
}
