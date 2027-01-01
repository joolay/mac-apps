import AppKit
import CryptoKit
import Foundation

@MainActor
final class Model: ObservableObject {
    @Published var games: [Game] = []
    @Published var removals: Set<Int> = []
    @Published var additions: [Addition] = []
    @Published var source = ""
    @Published var message = ""
    @Published var log: [String] = []
    @Published var busy = false
    @Published var adbReady = ADB.find() != nil
    @Published var needsReload = false
    @Published var library: URL
    @Published var wifiAddress: String { didSet { UserDefaults.standard.set(wifiAddress, forKey: "wifiAddress") } }

    private var store: Store?
    private var loadedHash = ""

    var systems: [String] { Array(Set(games.map(\.system))).sorted() }
    var connected: Bool { store != nil }
    var pending: Int { removals.count + additions.count }

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        library = UserDefaults.standard.string(forKey: "library").map { URL(fileURLWithPath: $0) } ?? documents.appendingPathComponent("JoolzArcade")
        wifiAddress = UserDefaults.standard.string(forKey: "wifiAddress") ?? ""
    }

    private func note(_ text: String) {
        message = text
        log.append("\(Date().formatted(date: .numeric, time: .standard))  \(text)")
    }

    /// Runs one job at a time, off the main thread, and shows what went wrong.
    private func job(_ title: String, _ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true; note(title)
        Task {
            do { try await work() } catch { note(error.localizedDescription) }
            busy = false
        }
    }

    nonisolated private static func background<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    nonisolated private static func hash(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func temp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("ja-\(UUID().uuidString).db") }

    nonisolated private static func stamp() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"; return f.string(from: Date())
    }

    // MARK: Connecting

    func chooseCard() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = "Choose the console's SD card (the drive that holds gameconsole.db)"
        panel.directoryURL = URL(fileURLWithPath: "/Volumes")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(CardStore(root: url))
    }

    func connectConsole() {
        guard let adb = ADB.find() else { note("Install adb first."); return }
        job("Looking for the console…") {
            let serial = try await Self.background { try adb.console() }
            try await self.load(AdbStore(adb: adb, serial: serial))
        }
    }

    private func open(_ s: Store) { job("Reading the catalogue…") { try await self.load(s) } }

    private func load(_ s: Store) async throws {
        let (list, digest) = try await Self.background { () -> ([Game], String) in
            guard try s.exists("gameconsole.db") else { throw ArcadeError("There is no gameconsole.db here. Is this the console's card?") }
            let local = Self.temp()
            try s.get("gameconsole.db", to: local)
            return (try Catalog.load(local), try Self.hash(local))
        }
        store = s; source = s.title; games = list; loadedHash = digest
        removals = []; additions = []
        note("\(list.count) games loaded.")
    }

    // MARK: Editing

    func addFiles(system: String) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "Choose game files for \(system). A .png with the same name becomes the artwork."
        guard panel.runModal() == .OK else { return }
        let known = Set(games.map(\.path) + additions.map(\.path))
        var skipped = 0
        for url in panel.urls where url.pathExtension.lowercased() != "png" {
            let a = Addition(source: url, system: system, name: url.deletingPathExtension().lastPathComponent)
            if known.contains(a.path) { skipped += 1 } else { additions.append(a) }
        }
        note("\(additions.count) games waiting to be added." + (skipped > 0 ? " \(skipped) already in the catalogue." : ""))
    }

    func apply(removeFiles: Bool) {
        guard let s = store, pending > 0 else { return }
        let ids = removals, new = additions, all = games, expected = loadedHash, lib = library
        job("Applying your changes…") {
            try await Self.background {
                let fm = FileManager.default
                let backups = lib.appendingPathComponent("Backups")
                try fm.createDirectory(at: backups, withIntermediateDirectories: true)
                let work = Self.temp()
                try s.get("gameconsole.db", to: work)
                guard try Self.hash(work) == expected else { throw ArcadeError("The catalogue changed since it was read. Connect again first.") }
                try fm.copyItem(at: work, to: backups.appendingPathComponent("gameconsole \(Self.stamp()).db"))
                try Catalog.apply(to: work, removing: ids, adding: new)
                for a in new {
                    if try s.exists(a.path) { throw ArcadeError("\(a.file) is already on the card. Nothing in the catalogue was changed.") }
                }
                for a in new {
                    try s.put(a.source, to: a.path)
                    if let image = a.image { try s.put(image, to: "roms/\(a.system)/images/\(a.base).png") }
                }
                try s.put(work, to: "gameconsole.db")
                let check = Self.temp()
                try s.get("gameconsole.db", to: check)
                guard try Self.hash(check) == Self.hash(work) else { throw ArcadeError("The catalogue didn't copy correctly. Restore the latest backup.") }
                let flag = Self.temp()
                try Data().write(to: flag)
                try s.put(flag, to: "gameconsole.db.state")
                guard removeFiles else { return }
                // Copy each file to the Mac before taking it off the card.
                let keptPaths = Set(all.filter { !ids.contains($0.id) }.map(\.path))
                let bin = lib.appendingPathComponent("Removed/\(Self.stamp())")
                for g in all where ids.contains(g.id) && !keptPaths.contains(g.path) {
                    guard try s.exists(g.path) else { continue }
                    let copy = bin.appendingPathComponent(g.path)
                    try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try s.get(g.path, to: copy)
                    try s.delete(g.path)
                }
            }
            try await self.load(s)
            self.needsReload = true
            self.note("Saved: \(ids.count) removed, \(new.count) added. Now reload the menu on the console.")
        }
    }

    // MARK: Backups

    var backups: [URL] {
        let folder = library.appendingPathComponent("Backups")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "db" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func restore(_ backup: URL) {
        guard let s = store else { note("Connect to the card or console first."); return }
        let lib = library
        job("Restoring \(backup.lastPathComponent)…") {
            try await Self.background {
                let current = Self.temp()
                try s.get("gameconsole.db", to: current)
                try FileManager.default.copyItem(at: current, to: lib.appendingPathComponent("Backups/gameconsole \(Self.stamp()) before restore.db"))
                try s.put(backup, to: "gameconsole.db")
                let flag = Self.temp()
                try Data().write(to: flag)
                try s.put(flag, to: "gameconsole.db.state")
            }
            try await self.load(s)
            self.needsReload = true
            self.note("Backup restored. Removed game files are in the Removed folder if you need them back.")
        }
    }

    func moveLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.message = "Choose where JoolzArcade keeps its library (a network drive is fine)"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let old = library, new = folder.appendingPathComponent("JoolzArcade")
        guard old != new else { return }
        job("Moving the library…") {
            try await Self.background {
                let fm = FileManager.default
                guard !fm.fileExists(atPath: new.path) else { throw ArcadeError("There is already a JoolzArcade folder there.") }
                if fm.fileExists(atPath: old.path) {
                    try fm.copyItem(at: old, to: new)
                    try fm.removeItem(at: old)
                } else { try fm.createDirectory(at: new, withIntermediateDirectories: true) }
            }
            self.library = new
            UserDefaults.standard.set(new.path, forKey: "library")
            self.note("Library is now at \(new.path).")
        }
    }

    // MARK: Console

    func installADB() {
        job("Downloading adb from Google…") {
            _ = try await ADB.install()
            self.adbReady = true
            self.note("adb is installed.")
        }
    }

    /// Clears the console menu's own data so that it imports the catalogue from the card again.
    func reloadMenu() {
        guard let adb = ADB.find() else { note("Install adb first."); return }
        job("Asking the console to re-read its card…") {
            let imported = try await Self.background { () -> Bool in
                let s = AdbStore(adb: adb, serial: try adb.console())
                guard try s.exists("gameconsole.db") else { throw ArcadeError("The console can't see a catalogue on its card. Put the edited card in the console first.") }
                // The menu deletes this marker every time it opens, so write it again just before the reset.
                // No force-stop first: the home screen would restart at once and use the marker up.
                let flag = Self.temp()
                try Data().write(to: flag)
                try s.put(flag, to: "gameconsole.db.state")
                let cleared = try s.sh("pm clear \(ADB.menuApp)")
                guard cleared.contains("Success") else { throw ArcadeError("The console refused to reset its menu: \(cleared)") }
                _ = try s.sh("am start -n \(ADB.menuActivity)")
                for _ in 0..<45 {
                    Thread.sleep(forTimeInterval: 2)
                    if try !s.exists("gameconsole.db.state") { return true }
                }
                return false
            }
            self.needsReload = !imported
            self.note(imported ? "The console read the new catalogue. Check its game list." :
                "The menu restarted but hasn't read the card yet. Finish any setup screens on the console and open its home screen.")
        }
    }

    func enableWifi() {
        guard let adb = ADB.find() else { note("Install adb first."); return }
        job("Switching on Wi-Fi control…") {
            let address = try await Self.background { () -> String in
                let serial = try adb.console()
                if serial.contains(":") { return serial }
                var ip = try adb.run(["-s", serial, "shell", "getprop", "dhcp.wlan0.ipaddress"])
                guard !ip.isEmpty else { throw ArcadeError("Connect the console to your Wi-Fi first.") }
                ip += ":5555"
                _ = try adb.run(["-s", serial, "tcpip", "5555"])
                Thread.sleep(forTimeInterval: 3)
                _ = try adb.run(["connect", ip])
                return ip
            }
            self.wifiAddress = address
            self.note("Wi-Fi control is on at \(address). You can unplug the cable. It lasts until the console restarts.")
        }
    }

    func connectWifi() {
        guard let adb = ADB.find(), !wifiAddress.isEmpty else { note("Enter the console's address first."); return }
        let address = wifiAddress.contains(":") ? wifiAddress : wifiAddress + ":5555"
        job("Connecting to \(address)…") {
            let reply = try await Self.background { try adb.run(["connect", address]) }
            guard reply.contains("connected") else { throw ArcadeError("\(reply). If the console restarted, plug it in once and switch Wi-Fi control on again.") }
            try await self.load(AdbStore(adb: adb, serial: address))
        }
    }
}
