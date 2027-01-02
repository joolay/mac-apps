import CryptoKit
import Foundation

/// Reads and writes the console's internal memory through its MediaTek chip, below Android,
/// using mtkclient (github.com/bkerler/mtkclient, GPL), which is downloaded on first use.
enum Firmware {
    static let commit = "f591dcffa90684ea6e6973c373dd06a8a0a5c640"
    static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("JoolzArcade")
    }
    static var tool: URL { support.appendingPathComponent("mtkclient-\(commit)") }
    static var python: URL { support.appendingPathComponent("mtk-venv/bin/python3") }
    static var runner: URL { support.appendingPathComponent("mtk-run.py") }
    /// Partitions a restore writes back. The boot loader and the radio data are deliberately not among them.
    static let restorable = ["android", "system", "bootimg", "boot", "recovery", "usrdata", "userdata"]

    // pyusb doesn't find the libusb that comes with libusb-package by itself.
    static let runnerSource = """
    import runpy, sys
    import libusb_package, usb.backend.libusb1
    library = str(libusb_package.get_library_path())
    original = usb.backend.libusb1.get_backend
    usb.backend.libusb1.get_backend = lambda find_library=None: original(find_library=lambda _: library)
    if usb.backend.libusb1.get_backend() is None:
        sys.exit("The USB library did not load.")
    tool = sys.argv.pop(1)
    sys.path.insert(0, tool)
    sys.argv[0] = tool + "/mtk.py"
    runpy.run_path(sys.argv[0], run_name="__main__")
    """

    /// mtkclient needs a newer Python than macOS has, so a self-contained one is downloaded (python-build-standalone).
    static let pythonRelease = "20261215"
    static var ownPython: URL { support.appendingPathComponent("python/bin/python3") }

    private static func installPython(say: (String) -> Void) async throws {
        if FileManager.default.fileExists(atPath: ownPython.path) { return }
        say("Downloading Python for the firmware tool…")
        struct Asset: Decodable { let name: String; let browser_download_url: URL; let digest: String? }
        struct Release: Decodable { let assets: [Asset] }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/astral-sh/python-build-standalone/releases/tags/\(pythonRelease)")!)
        // The build machine passes its own token so it isn't rate limited. Macs have none.
        if let token = ProcessInfo.processInfo.environment["GITHUB_TOKEN"] { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, reply) = try await URLSession.shared.data(for: request)
        guard (reply as? HTTPURLResponse)?.statusCode == 200 else { throw ArcadeError("GitHub didn't list the Python download. Try again in an hour.") }
        let assets = try JSONDecoder().decode(Release.self, from: data).assets
        guard let asset = assets.first(where: { $0.name.hasPrefix("cpython-3.12.") && $0.name.hasSuffix("x86_64-apple-darwin-install_only.tar.gz") }),
              let digest = asset.digest else { throw ArcadeError("That Python download isn't there any more. Tell Claude.") }
        let (file, response) = try await URLSession.shared.download(from: asset.browser_download_url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ArcadeError("Python didn't download. Try again.") }
        guard "sha256:" + (try sha256(file)) == digest else { throw ArcadeError("The Python download was damaged. Try again.") }
        guard try shell("/usr/bin/tar", ["-xzf", file.path, "-C", support.path]).code == 0 else { throw ArcadeError("Python didn't unpack.") }
    }

    static var ready: Bool { FileManager.default.fileExists(atPath: support.appendingPathComponent("mtk-ready-\(commit)").path) }

    static func setUp(say: @escaping (String) -> Void) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try runnerSource.write(to: runner, atomically: true, encoding: .utf8)
        if ready { return }
        say("Downloading the firmware tool (mtkclient)…")
        let url = URL(string: "https://codeload.github.com/bkerler/mtkclient/zip/\(commit)")!
        let (zip, response) = try await URLSession.shared.download(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ArcadeError("The firmware tool didn't download. Try again.") }
        try? fm.removeItem(at: tool)
        func must(_ path: String, _ args: [String]) throws {
            let r = try shell(path, args)
            guard r.code == 0 else { throw ArcadeError("Setting up the firmware tool failed: \(r.out.suffix(400))") }
        }
        try must("/usr/bin/ditto", ["-x", "-k", zip.path, support.path])
        try await installPython(say: say)
        say("Setting up the firmware tool. This happens once…")
        try? fm.removeItem(at: support.appendingPathComponent("mtk-venv"))
        try must(ownPython.path, ["-m", "venv", support.appendingPathComponent("mtk-venv").path])
        try must(python.path, ["-m", "pip", "install", "--quiet", "--only-binary=:all:",
                               "pyusb==1.3.1", "pyserial==3.5", "colorama==0.4.6", "libusb-package", "pycryptodome", "pycryptodomex"])
        try must(python.path, ["-I", runner.path, tool.path, "--help"])
        try Data().write(to: support.appendingPathComponent("mtk-ready-\(commit)"))
    }

    /// The last percentage mtkclient printed, as 0...1.
    static func percent(_ text: String) -> Double? {
        var found: Range<String.Index>?
        var from = text.startIndex
        while let r = text.range(of: #"\d+(\.\d+)?%"#, options: .regularExpression, range: from..<text.endIndex) { found = r; from = r.upperBound }
        return found.flatMap { Double(text[$0].dropLast()) }.map { $0 / 100 }
    }

    /// The size of the console's memory as mtkclient reported it.
    static func flashSize(_ log: String) -> Int? {
        guard let r = log.range(of: #"with flash size 0x[0-9a-fA-F]+"#, options: .regularExpression) else { return nil }
        return Int(log[r].split(separator: "x").last ?? "", radix: 16)
    }

    /// Runs one mtkclient command in `folder`, adding its output to firmware-log.txt there.
    static func run(_ args: [String], in folder: URL, progress: @escaping (Double) -> Void,
                    say: @escaping (String) -> Void, stop: @escaping () -> Bool) throws -> String {
        // Left-over state from an earlier connection confuses the next one.
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(".state"))
        let p = Process()
        p.executableURL = python
        p.arguments = ["-u", "-I", runner.path, tool.path] + args
        p.currentDirectoryURL = folder
        let out = folder.appendingPathComponent("firmware-log.txt")
        if !FileManager.default.fileExists(atPath: out.path) { try Data().write(to: out) }
        let write = try FileHandle(forWritingTo: out)
        let start = try write.seekToEnd()
        p.standardOutput = write; p.standardError = write
        let read = try FileHandle(forReadingFrom: out)
        try read.seek(toOffset: start)
        var text = "", connected = false
        try p.run()
        defer { if p.isRunning { p.terminate() } }
        while true {
            let running = p.isRunning
            text += String(decoding: (try read.readToEnd()) ?? Data(), as: UTF8.self)
            let tail = String(text.suffix(600))
            if let f = percent(tail) { progress(f) }
            if !connected && (text.contains("Handshake successful") || text.contains("Device detected")) {
                connected = true; say("Console found. Keep the cable in and the Mac awake…")
            }
            if !running { break }
            if stop() { throw ArcadeError("Stopped.") }
            Thread.sleep(forTimeInterval: 0.5)
        }
        guard p.terminationStatus == 0 else { throw ArcadeError("The firmware tool stopped with an error. Use Copy firmware log and paste it to Claude.") }
        return text
    }

    private static func size(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }

    static func partitions(_ backup: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: backup.appendingPathComponent("partitions"), includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { $0.pathExtension == "bin" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func sha256(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        var hash = SHA256()
        while let chunk = try autoreleasepool(invoking: { try h.read(upToCount: 4 << 20) }), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Marks a backup as complete only if the whole memory and the partitions really arrived.
    static func check(_ backup: URL, log: String) throws {
        let full = backup.appendingPathComponent("flash.bin")
        guard let expected = flashSize(log), expected > 0, size(full) == expected else {
            throw ArcadeError("The backup is incomplete, so it isn't marked usable. Use Copy firmware log and paste it to Claude.")
        }
        let parts = partitions(backup).filter { size($0) > 0 }
        guard parts.contains(where: { ["android", "system"].contains($0.deletingPathExtension().lastPathComponent.lowercased()) }) else {
            throw ArcadeError("The Android partition didn't save, so this backup isn't marked usable.")
        }
        var sums = ["flash.bin": try sha256(full)]
        for p in parts { sums["partitions/\(p.lastPathComponent)"] = try sha256(p) }
        try JSONEncoder().encode(sums).write(to: backup.appendingPathComponent("complete.json"))
    }

    static func complete(_ backup: URL) -> Bool { FileManager.default.fileExists(atPath: backup.appendingPathComponent("complete.json").path) }

    /// The `w` command that puts the Android partitions of a checked backup back.
    static func restoreArguments(_ backup: URL) throws -> [String] {
        guard let data = try? Data(contentsOf: backup.appendingPathComponent("complete.json")),
              let sums = try? JSONDecoder().decode([String: String].self, from: data) else {
            throw ArcadeError("That backup never finished, so it can't be restored.")
        }
        let parts = partitions(backup).filter { restorable.contains($0.deletingPathExtension().lastPathComponent.lowercased()) }
        guard !parts.isEmpty else { throw ArcadeError("That backup has no Android partitions.") }
        for p in parts where try sha256(p) != sums["partitions/\(p.lastPathComponent)"] {
            throw ArcadeError("\(p.lastPathComponent) has changed since it was backed up. Nothing was written to the console.")
        }
        return ["w", parts.map { $0.deletingPathExtension().lastPathComponent }.joined(separator: ","),
                parts.map { "partitions/\($0.lastPathComponent)" }.joined(separator: ",")]
    }
}
