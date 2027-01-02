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
    @Published var progress: Double?
    @Published var inLibrary: Set<String> = []
    @Published var details: [String: Details] = [:]
    @Published var artVersion = 0
    var artStamp: String { "\(inLibrary.count) \(artVersion)" }
    private let stopFlag = StopFlag()
    @Published var library: URL
    @Published var wifiAddress: String { didSet { UserDefaults.standard.set(wifiAddress, forKey: "wifiAddress") } }

    private var store: Store?
    private var loadedHash = ""
    private var wantsImport = false
    private var lastBeacon = Date.distantPast
    @Published var companion: (host: String, port: UInt16)?

    @Published var consoles: [ConsoleProfile] = []
    @Published var selected: String? { didSet { UserDefaults.standard.set(selected ?? "", forKey: "console") } }
    @Published var libraryGames: [Game] = []
    /// Flagged games you've checked and want left alone, by file name.
    @Published var fine: Set<String> = []
    @Published var listView = false { didSet { saveCardSettings() } }
    @Published var removeFiles = false { didSet { saveCardSettings() } }
    @Published var showConsolePage = false
    private var loadedLayout: Layout?
    private var rescan = false

    var console: ConsoleProfile? { consoles.first { $0.id == selected } }
    var consoleKey: String { console?.id ?? "ps202" }
    var tag: String { console?.tag ?? "PS202" }
    var layout: Layout? { connected ? loadedLayout : console?.layout }
    /// Android-flavoured device, stock menu or vamanOS: still the same adb-reachable Android underneath.
    var isAndroid: Bool { console?.layout == .android || console?.layout == .vamanos }
    var isVamanOS: Bool { console?.layout == .vamanos }
    /// The open card or console belongs to the Android menu kind.
    var androidLoaded: Bool { connected && (loadedLayout == .android || loadedLayout == .vamanos) }

    var systems: [String] {
        let base: URL? = loadedLayout == .easyroms ? cardRoot : loadedLayout == .vamanos ? cardRoot?.appendingPathComponent("roms") : nil
        let folders = base.map { Array(Cards.systemFolders($0).keys) } ?? []
        return Array(Set(games.map(\.system) + folders)).sorted()
    }
    var connected: Bool { store != nil }
    var isCard: Bool { store is CardStore }
    var cardRoot: URL? { (store as? CardStore)?.root }
    var gamesFolder: URL { library.appendingPathComponent("Games") }
    var pending: Int { removals.count + additions.count }

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        library = UserDefaults.standard.string(forKey: "library").map { URL(fileURLWithPath: $0) } ?? documents.appendingPathComponent("JoolzArcade")
        wifiAddress = UserDefaults.standard.string(forKey: "wifiAddress") ?? ""
        consoles = ConsoleProfile.load(library)
        let last = UserDefaults.standard.string(forKey: "console") ?? "ps202"
        selected = consoles.contains { $0.id == last } ? last : nil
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
            stopFlag.stop = false
            do { try await work() } catch { note(error.localizedDescription) }
            busy = false; progress = nil
            if wantsImport { wantsImport = false; importBackups() }
            if rescan { rescan = false; autoload() }
        }
    }

    nonisolated private static func background<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    nonisolated private static func hash(_ url: URL) throws -> String { try Cards.hash(url) }

    nonisolated private static func temp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("ja-\(UUID().uuidString).db") }

    /// Whether the current device already has its original backup of this kind.
    func has(_ kind: String) -> Bool { Vault.hasOriginal(kind, device: tag, in: library) }
    /// A backup may only go back onto the device it came from.
    func fits(_ backup: URL) -> Bool { console != nil && Vault.device(of: backup) == tag }

    nonisolated private static func stamp() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"; return f.string(from: Date())
    }

    // MARK: Devices and cards

    func select(_ id: String?) {
        guard !busy, id != selected else { return }
        close()
        selected = id
        autoload()
    }

    private func close() {
        store = nil; loadedLayout = nil; source = ""; games = []; removals = []; additions = []; needsReload = false
        Artwork.clear(); artVersion += 1
    }

    func add(name: String, preset: String, layout: Layout, card: URL?) {
        guard !busy else { return }
        let profile = ConsoleProfile(id: "dev" + UUID().uuidString.prefix(6).lowercased(), name: name, preset: preset, layout: layout)
        consoles.append(profile)
        do { try ConsoleProfile.save(consoles, library) } catch { note(error.localizedDescription) }
        close(); selected = profile.id
        note("\(name) added.")
        if let card {
            do { try CardSettings(console: profile).write(card) } catch { note("\(name) added, but its settings couldn't be written to the card: \(error.localizedDescription)") }
            openCard(card)
        }
    }

    /// Changes how the currently selected device keeps its games (e.g. once vamanOS replaces its menu).
    private func setLayout(_ layout: Layout) {
        guard let id = selected, let i = consoles.firstIndex(where: { $0.id == id }) else { return }
        consoles[i].layout = layout
        try? ConsoleProfile.save(consoles, library)
    }

    // MARK: Preparing a blank SD card

    /// Erases a disk, partitions it the way `profile`'s device expects, marks it as that device's
    /// card, and (optionally) copies every game from your library onto it.
    func prepareCard(disk: CardPrep.Disk, for profileId: String, exFAT: Bool, copyLibrary: Bool) {
        guard !busy, let profile = consoles.first(where: { $0.id == profileId }) else { return }
        let libraryFolder = gamesFolder, stop = stopFlag
        job("Partitioning \(disk.name) (\(disk.size)) for \(profile.name)…") {
            let parts = CardPrep.plan(for: profile.layout, exFAT: exFAT)
            let mounts = try await Self.background { try CardPrep.partition(disk, parts) }
            guard let gamesRoot = mounts.last else { throw ArcadeError("The card didn't mount after partitioning.") }
            try CardSettings(console: profile).write(gamesRoot)
            var summary = "Card ready for \(profile.name)."
            if copyLibrary {
                self.say("Copying your library's games onto the card…")
                let base = profile.layout == .vamanos ? gamesRoot.appendingPathComponent("roms") : gamesRoot
                let list = try await Self.background { () -> [(system: String, file: String)] in
                    let fm = FileManager.default
                    let romsFolder = libraryFolder.appendingPathComponent("roms")
                    var all: [(String, String)] = []
                    for system in ((try? fm.contentsOfDirectory(atPath: romsFolder.path)) ?? []).sorted() {
                        let dir = romsFolder.appendingPathComponent(system)
                        for file in (((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }).sorted() {
                            var isDir: ObjCBool = false
                            guard fm.fileExists(atPath: dir.appendingPathComponent(file).path, isDirectory: &isDir), !isDir.boolValue else { continue }
                            all.append((system, file))
                        }
                    }
                    return all
                }
                var copied = 0, skipped = 0
                for (system, file) in list {
                    if stop.stop { break }
                    let dest = base.appendingPathComponent("\(system)/\(file)")
                    if FileManager.default.fileExists(atPath: dest.path) { skipped += 1; continue }
                    do {
                        try await Self.background {
                            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try Files.copy(libraryFolder.appendingPathComponent("roms/\(system)/\(file)"), dest)
                        }
                        copied += 1
                    } catch { skipped += 1 }
                }
                summary += " Copied \(copied) games" + (skipped > 0 ? ", \(skipped) already there or skipped." : ".")
            }
            self.selected = profile.id
            try await self.load(CardStore(root: gamesRoot), profile.layout)
            self.note(summary)
        }
    }

    func forget(_ id: String) {
        guard !busy else { return }
        if selected == id { select(nil) }
        consoles.removeAll { $0.id == id }
        do { try ConsoleProfile.save(consoles, library) } catch { note(error.localizedDescription) }
    }

    func chooseCard() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = "Choose the device's game card"
        panel.directoryURL = URL(fileURLWithPath: "/Volumes")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openCard(url)
    }

    /// Opens a card for the device it belongs to.
    func openCard(_ url: URL) {
        guard !busy else { return }
        guard let found = Layout.detect(url) else { note("I don't recognise the card at \(url.path). Use Add device to get a report of it."); return }
        let owner = CardSettings.read(url).flatMap { s in consoles.first { $0.id == s.console.id && $0.layout == found } }
        let same = consoles.filter { $0.layout == found }
        guard let target = owner ?? (console?.layout == found ? console : (same.count == 1 ? same.first : nil)) else {
            note("This is a \(found.title) card. Choose its device on the Console page first."); return
        }
        if target.id != selected { close(); selected = target.id }
        UserDefaults.standard.set(url.path, forKey: "card.\(target.id)")
        let settings = CardSettings.read(url)
        open(CardStore(root: url), found, settings: settings)
    }

    /// Opens the selected device's card if it is in the Mac.
    func autoload() {
        guard let wanted = console else { return }
        guard !busy else { rescan = true; return }
        guard store == nil else { return }
        let remembered = UserDefaults.standard.string(forKey: "card.\(wanted.id)") ?? (wanted.id == "ps202" ? UserDefaults.standard.string(forKey: "card") : nil)
        let places = Volumes.mounted() + (remembered.map { [URL(fileURLWithPath: $0)] } ?? [])
        // A card that says it is this device's wins; otherwise one of the right kind that no other device can claim.
        let onlyOne = consoles.filter { $0.layout == wanted.layout }.count == 1
        let match = places.first { CardSettings.read($0)?.console.id == wanted.id && Layout.detect($0) == wanted.layout }
            ?? places.first { url in
                guard Layout.detect(url) == wanted.layout else { return false }
                if let other = CardSettings.read(url)?.console.id, consoles.contains(where: { $0.id == other }) { return false }
                return onlyOne || url.path == remembered
            }
        if let match { openCard(match) }
    }

    /// Notices cards being put in and taken out.
    func watchCards() {
        let centre = NSWorkspace.shared.notificationCenter
        centre.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.autoload() }
        }
        centre.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.busy, let root = self.cardRoot, !FileManager.default.fileExists(atPath: root.path) else { return }
                self.close()
                self.note("The card was taken out.")
            }
        }
    }

    private func saveCardSettings() {
        guard let root = cardRoot, let console else { return }
        try? CardSettings(console: console, listView: listView, removeFiles: removeFiles).write(root)
    }

    /// At launch: open the selected device's card, then add any backed-up games the library doesn't have yet.
    func startUp() {
        watchCards()
        refreshLibrary()
        wantsImport = true
        autoload()
        if !busy { wantsImport = false; importBackups() }
    }

    func importBackups() {
        let backups = cardBackups, folder = gamesFolder, stop = stopFlag
        let record = folder.appendingPathComponent("imported.json")
        let done = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: record))) ?? []
        let waiting = backups.filter { !done.contains($0.lastPathComponent) }
        guard !waiting.isEmpty else { return }
        let keys = Dictionary(consoles.map { ($0.tag, $0.id) }, uniquingKeysWith: { a, _ in a })
        job("Adding games from your card backups to the library…") {
            var copied = 0, there = 0
            for (tag, list) in Dictionary(grouping: waiting, by: Vault.device) {
                let key = keys[tag] ?? tag.lowercased()
                let r = try await Self.background {
                    try Vault.importBackups(list, console: key, into: folder, progress: self.report, stop: { stop.stop })
                }
                copied += r.copied; there += r.already + r.duplicates
            }
            self.refreshLibrary()
            self.note((stop.stop ? "Stopped. It carries on next time. " : "")
                      + "Added \(copied) games from your backups to the library; \(there) were already there.")
        }
    }

    /// Used by the build: show a made-up card on the Games screen, then the device picker, then quit.
    func openDemo() {
        guard let card = try? SelfTest.demoCard() else { exit(1) }
        library = card.appendingPathComponent("library")
        consoles = ConsoleProfile.builtIn; selected = "ps202"
        open(CardStore(root: card), .android, settings: nil)
        Task {
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            Snapshot.take("ui.png")
            guard games.count == 60 else { print("error: demo card didn't load: \(message)"); exit(1) }
            showConsolePage = true
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            Snapshot.take("ui2.png")
            print("UITEST OK"); exit(0)
        }
    }

    func connectConsole() {
        guard let adb = ADB.find() else { note("Install adb first."); return }
        job("Looking for the console…") {
            let serial = try await Self.background { try adb.console() }
            let vaman = try await Self.background { adb.isVamanOS(serial) }
            try await self.load(AdbStore(adb: adb, serial: serial), vaman ? .vamanos : .android)
        }
    }

    private func open(_ s: Store, _ layout: Layout, settings: CardSettings?) {
        job("Reading the games…") {
            try await self.load(s, layout)
            if let settings, settings.console.id == self.selected { self.listView = settings.listView; self.removeFiles = settings.removeFiles }
            else { self.listView = false; self.removeFiles = false }
            self.saveCardSettings()
        }
    }

    private func load(_ s: Store, _ layout: Layout) async throws {
        if console?.layout != layout { selected = consoles.first { $0.layout == layout }?.id }
        let (list, digest) = try await Self.background { try Cards.load(s, layout) }
        store = s; loadedLayout = layout; source = s.title; games = list; loadedHash = digest
        removals = []; additions = []
        Artwork.clear()
        artVersion += 1
        // Keep the first game list seen for this device: the original to go back to.
        let lib = library, tag = self.tag
        let saved = try await Self.background { () -> Bool in
            guard let file = layout.listFile else { return false }
            let folder = lib.appendingPathComponent("Backups")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if Vault.hasOriginal("Backups", device: tag, in: lib) { return false }
            let local = Self.temp()
            try s.get(file, to: local)
            try FileManager.default.copyItem(at: local, to: folder.appendingPathComponent("gameconsole \(Self.stamp()) [\(tag)].db"))
            return true
        }
        refreshLibrary()
        note("\(list.count) games loaded." + (saved ? " The game list was backed up." : ""))
    }

    // MARK: Editing

    /// The folder on the card for a system.
    private func folder(for system: String) -> String {
        if loadedLayout == .easyroms, let root = cardRoot { return Cards.systemFolders(root)[system] ?? system }
        return "roms/\(system)"
    }

    func addFiles(system: String) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "Choose game files for \(system). A .png with the same name becomes the artwork."
        guard panel.runModal() == .OK else { return }
        queue(panel.urls.filter { $0.pathExtension.lowercased() != "png" }.map {
            Addition(source: $0, system: system, name: $0.deletingPathExtension().lastPathComponent, folder: folder(for: system))
        })
    }

    /// A game from the library, to be put on the open card when changes are saved.
    func addToConsole(_ game: Game) {
        var addition = Addition(source: gamesFolder.appendingPathComponent(game.path), system: game.system, name: game.name,
                                folder: folder(for: game.system))
        // Send the picture you picked, or a scraped one if the game has none.
        let key = ArtChoices.key(game.system, game.path)
        addition.art = ArtChoices.picked(library, key) ?? (addition.image == nil ? ArtChoices.candidates(library, key).first : nil)
        queue([addition])
    }

    var canAdd: Bool { connected && loadedLayout != .gamestick }

    private func queue(_ list: [Addition]) {
        guard canAdd else { note("Open a card or console first. Adding isn't supported for the game stick yet."); return }
        var known = Set((games.map(\.path) + additions.map(\.path)).map { $0.lowercased() })
        var skipped = 0
        for a in list {
            let sameContents = (cardRoot.map { Vault.twin(of: a.source, in: $0.appendingPathComponent(a.folder)) != nil } ?? false) ||
                additions.contains { $0.system == a.system && FileManager.default.contentsEqual(atPath: $0.source.path, andPath: a.source.path) }
            if known.contains(a.path.lowercased()) || sameContents { skipped += 1 }
            else { additions.append(a); known.insert(a.path.lowercased()) }
        }
        note("\(additions.count) games waiting to be added; save them on the Changes page." + (skipped > 0 ? " \(skipped) skipped because they are already there." : ""))
    }

    func apply(removeFiles: Bool) {
        guard let s = store, let layout = loadedLayout, pending > 0 else { return }
        let ids = removals, new = additions, all = games, expected = loadedHash, lib = library, tag = self.tag
        let root = cardRoot
        job("Applying your changes…") {
            try await Self.background {
                let fm = FileManager.default
                let backups = lib.appendingPathComponent("Backups")
                try fm.createDirectory(at: backups, withIntermediateDirectories: true)
                // Copy each file to the Mac before taking it off the card.
                func takeOff() throws {
                    let keptPaths = Set(all.filter { !ids.contains($0.id) }.map(\.path))
                    let bin = lib.appendingPathComponent("Removed/\(Self.stamp()) [\(tag)]")
                    for g in all where ids.contains(g.id) && !keptPaths.contains(g.path) {
                        let parts = [g.path] + (root.map { Cards.companions(g.path, root: $0) } ?? [])
                        for rel in parts where try s.exists(rel) {
                            let copy = bin.appendingPathComponent(rel)
                            try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try s.get(rel, to: copy)
                            try s.delete(rel)
                        }
                    }
                }
                func putOn() throws {
                    for a in new {
                        if try s.exists(a.path) { throw ArcadeError("\(a.file) is already on the card. Nothing was changed.") }
                    }
                    for a in new {
                        try s.put(a.source, to: a.path)
                        if let image = a.image { try s.put(image, to: "\((a.path as NSString).deletingLastPathComponent)/images/\(a.base).png") }
                    }
                }
                guard let list = layout.listFile else {   // the folders are the list
                    try putOn()
                    try takeOff()
                    return
                }
                let work = Self.temp()
                try s.get(list, to: work)
                guard try Self.hash(work) == expected else { throw ArcadeError("The game list changed since it was read. Open the card again first.") }
                if !Vault.hasOriginal("Backups", device: tag, in: lib) {
                    try fm.copyItem(at: work, to: backups.appendingPathComponent("gameconsole \(Self.stamp()) [\(tag)].db"))
                }
                if layout == .android { try Catalog.apply(to: work, removing: ids, adding: new) }
                else { try Cards.removeFromStick(work, ids: ids) }
                try putOn()
                try s.put(work, to: list)
                let check = Self.temp()
                try s.get(list, to: check)
                guard try Self.hash(check) == Self.hash(work) else { throw ArcadeError("The game list didn't copy correctly. Restore the backup.") }
                if layout == .android {
                    let flag = Self.temp()
                    try Data().write(to: flag)
                    try s.put(flag, to: "gameconsole.db.state")
                }
                if removeFiles { try takeOff() }
            }
            try await self.load(s, layout)
            self.needsReload = layout == .android
            self.note("Saved: \(ids.count) removed, \(new.count) added." + (layout == .android ? " Now reload the menu on the console." : ""))
        }
    }

    // MARK: Library and full backups

    func artwork(_ game: Game, size: Int, fetch: Bool) async -> NSImage? {
        // Don't talk to the console while a copy or save is running.
        await Artwork.find(game, console: consoleKey, library: gamesFolder, store: store, size: size, fetch: fetch && !busy)
    }

    func stopJob() { stopFlag.stop = true }

    private nonisolated func report(_ done: Int, _ total: Int) {
        guard done % 20 == 0 || done == total else { return }
        Task { @MainActor in self.progress = Double(done) / Double(max(total, 1)) }
    }

    /// Looks up missing artwork and details for the given games.
    func findDetails(_ ids: Set<Int>?, writeCard: Bool, mine: Bool = false) {
        let all = mine ? libraryGames : games
        let chosen = ids.map { set in all.filter { set.contains($0.id) } } ?? all
        let lib = library, card = mine ? nil : cardRoot, stop = stopFlag, key = mine ? "library" : consoleKey
        job("Looking up \(chosen.count) games…") {
            let r = try await Scraper.run(chosen, console: key, library: lib, card: card, writeCard: writeCard,
                                          progress: self.report, stop: { stop.stop })
            Artwork.clear()
            self.artVersion += 1
            self.refreshLibrary()
            self.note((stop.stop ? "Stopped. " : "") + "Found \(r.pictures) pictures and details for \(r.details) games. \(r.notFound) had no match." +
                      (r.failed > 0 ? " \(r.failed) pictures didn't download or save." : ""))
        }
    }

    /// Where a game's scraped pictures and your pick are filed.
    func artKey(_ game: Game) -> String {
        ArtChoices.key(game.system, Artwork.index(gamesFolder)[Vault.key(consoleKey, game.path)] ?? game.path)
    }

    func originalArt(_ game: Game) -> URL? {
        var places: [URL] = []
        if let own = Artwork.index(gamesFolder)[Vault.key(consoleKey, game.path)] {
            places.append(gamesFolder.appendingPathComponent(Vault.artwork(system: game.system, path: own)))
        }
        if let card = cardRoot { places.append(card.appendingPathComponent(Vault.artwork(game))) }
        places.append(gamesFolder.appendingPathComponent(Vault.artwork(game)))
        return places.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func pickArt(_ game: Game, _ file: URL?) {
        do { try ArtChoices.pick(library, artKey(game), file) }
        catch { note("Couldn't save that: \(error.localizedDescription)") }
        artVersion += 1
    }

    func scrape(_ list: [Game], mine: Bool, boxes: Int, screens: Bool) {
        let lib = library, stop = stopFlag, key = mine ? "library" : consoleKey
        job("Scraping artwork for \(list.count) games…") {
            let r = try await Scraper.collect(list, console: key, library: lib, boxes: boxes, screens: screens,
                                              progress: self.report, stop: { stop.stop })
            self.artVersion += 1
            self.refreshLibrary()
            self.note((stop.stop ? "Stopped. " : "") + "\(r.pictures) new pictures to choose from. \(r.notFound) games had no match." +
                      (r.failed > 0 ? " \(r.failed) didn't download; run it again to retry." : ""))
        }
    }

    func markFine(_ list: [Game]) {
        fine.formUnion(list.map(Flags.key))
        do {
            try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
            try JSONEncoder().encode(fine.sorted()).write(to: library.appendingPathComponent("flags-ok.json"), options: .atomic)
        } catch { note("Couldn't save that: \(error.localizedDescription)") }
    }

    /// Takes games out of the library, into the Trash. Cards aren't touched.
    func trashFromLibrary(_ list: [Game]) {
        guard !busy else { return }
        var moved = 0
        for game in list {
            do { try FileManager.default.trashItem(at: gamesFolder.appendingPathComponent(game.path), resultingItemURL: nil); moved += 1 }
            catch { note("\(game.name) couldn't go to the Trash: \(error.localizedDescription)"); break }
        }
        if moved > 0 { note("\(moved) games moved from your library to the Trash.") }
        artVersion += 1
        refreshLibrary()
    }

    func refreshLibrary() {
        let ok = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: library.appendingPathComponent("flags-ok.json")))) ?? []
        if Set(ok) != fine { fine = Set(ok) }
        details = Scraper.loadDetails(library)
        let folder = gamesFolder, list = games, key = consoleKey
        Task {
            let found = try? await Self.background { () -> (Set<String>, [Game]) in
                let known = Vault.index(folder)
                var titles = Vault.titles(folder), mine: Set<String> = [], learnt = false
                for g in list {
                    guard let rel = Vault.libraryPath(g, console: key, in: folder, index: known) else { continue }
                    mine.insert(g.path)
                    if titles[rel] == nil { titles[rel] = g.name; learnt = true }
                }
                if learnt { try? Vault.saveTitles(titles, folder) }
                return (mine, Cards.library(folder, titles: titles))
            }
            inLibrary = found?.0 ?? []
            libraryGames = found?.1 ?? []
        }
    }

    func copyToLibrary(_ ids: Set<Int>?) {
        guard let s = store else { return }
        let chosen = ids.map { set in games.filter { set.contains($0.id) } } ?? games
        let folder = gamesFolder, stop = stopFlag, key = consoleKey
        job("Copying \(chosen.count) games to your library…") {
            let result = try await Self.background {
                try Vault.copyToLibrary(chosen, from: s, console: key, into: folder, progress: self.report, stop: { stop.stop })
            }
            self.refreshLibrary()
            var text = (stop.stop ? "Stopped. " : "") + "\(result.copied) games copied to your library."
            if result.already > 0 { text += " \(result.already) were already there." }
            if result.duplicates > 0 { text += " \(result.duplicates) were duplicates under another name and weren't stored twice." }
            if result.renamed > 0 { text += " \(result.renamed) shared a name with a different game and were kept as a second copy." }
            if result.missing > 0 { text += " \(result.missing) are listed but their files aren't on the card." }
            self.note(text)
        }
    }

    func backUpCatalogue() {
        guard let s = store, let file = loadedLayout?.listFile, !alreadyHave("Backups") else { return }
        let folder = library.appendingPathComponent("Backups"), tag = self.tag
        job("Backing up the game list…") {
            try await Self.background {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let local = Self.temp()
                try s.get(file, to: local)
                try FileManager.default.copyItem(at: local, to: folder.appendingPathComponent("gameconsole \(Self.stamp()) [\(tag)].db"))
            }
            self.note("Game list backed up.")
        }
    }

    func backUpCard() {
        guard let card = (store as? CardStore)?.root else { note("Put the card in your Mac and open it first."); return }
        if alreadyHave("Card backups") { return }
        let folder = library.appendingPathComponent("Card backups/\(Self.stamp()) [\(tag)]"), stop = stopFlag
        job("Backing up the whole card. This takes a while…") {
            try await Self.background {
                try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Vault.backUpCard(card, to: folder, progress: self.report, stop: { stop.stop })
            }
            self.note("Whole card backed up.")
            self.wantsImport = true
        }
    }

    /// A card backup that was stopped or hit an error. The next backup carries on from it.
    var hasUnfinishedBackup: Bool {
        let folder = library.appendingPathComponent("Card backups")
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return found.contains { $0.pathExtension == "unfinished" }
    }

    var cardBackups: [URL] {
        let folder = library.appendingPathComponent("Card backups")
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return found.filter { $0.pathExtension != "unfinished" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func putBack(_ backup: URL) {
        guard let s = store, let layout = loadedLayout, let card = cardRoot else { note("Put the card in your Mac and open it first."); return }
        guard fits(backup) else { note("That backup is from another device, so it wasn't put on this card."); return }
        job("Putting the card back as it was…") {
            let count = try await Self.background {
                let n = try Vault.putBack(backup, to: card, progress: self.report)
                if layout == .android {
                    let flag = Self.temp()
                    try Data().write(to: flag)
                    try s.put(flag, to: "gameconsole.db.state")
                }
                return n
            }
            try await self.load(s, layout)
            self.needsReload = layout == .android
            self.note("\(count) files put back from \(backup.lastPathComponent).")
        }
    }

    // MARK: Backups

    /// Failed attempts, and any successful backup beyond the original of its kind.
    var unneededBackups: [URL] { busy ? [] : Vault.failedBackups(in: library) + Vault.extraBackups(in: library) }

    /// One original is kept of each kind for each device. It has to be deleted before a new one is made.
    private func alreadyHave(_ kind: String) -> Bool {
        guard Vault.hasOriginal(kind, device: tag, in: library) else { return false }
        note("You already have this device's original backup. Delete it on the Backups page if you want a new one.")
        return true
    }

    /// Moves backups to the Trash, so a wrong click can be undone.
    func trash(_ urls: [URL]) {
        guard !busy else { return }
        var moved = 0
        for url in urls {
            do { try FileManager.default.trashItem(at: url, resultingItemURL: nil); moved += 1 }
            catch { note("\(url.lastPathComponent) couldn't go to the Trash: \(error.localizedDescription) Use Show in Finder to delete it."); return }
        }
        note(moved == 1 ? "Backup moved to the Trash." : "\(moved) backups moved to the Trash.")
    }

    var backups: [URL] {
        let folder = library.appendingPathComponent("Backups")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "db" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func restore(_ backup: URL) {
        guard let s = store, let layout = loadedLayout, let file = layout.listFile else { note("Open the card or console first."); return }
        guard fits(backup) else { note("That game list is from another device, so it wasn't restored."); return }
        let lib = library, tag = self.tag, key = consoleKey
        job("Restoring \(backup.lastPathComponent)…") {
            try await Self.background {
                let current = Self.temp()
                try s.get(file, to: current)
                if !Vault.hasOriginal("Backups", device: tag, in: lib) {
                    try FileManager.default.copyItem(at: current, to: lib.appendingPathComponent("Backups/gameconsole \(Self.stamp()) original [\(tag)].db"))
                }
                try s.put(backup, to: file)
                if layout == .android {
                    let flag = Self.temp()
                    try Data().write(to: flag)
                    try s.put(flag, to: "gameconsole.db.state")
                }
                let removed = lib.appendingPathComponent("Removed")
                let bins = ((try? FileManager.default.contentsOfDirectory(at: removed, includingPropertiesForKeys: nil)) ?? [])
                    .sorted { $0.lastPathComponent > $1.lastPathComponent }
                var folders = bins
                folders += (try? FileManager.default.contentsOfDirectory(at: lib.appendingPathComponent("Card backups"), includingPropertiesForKeys: nil, options: .skipsHiddenFiles))?
                    .filter { $0.pathExtension != "unfinished" } ?? []
                folders = folders.filter { Vault.device(of: $0) == tag }
                let listed = try Cards.list(backup, layout)
                _ = try Vault.replaceMissing(listed, on: s, console: key, library: lib.appendingPathComponent("Games"), folders: folders)
            }
            try await self.load(s, layout)
            self.needsReload = layout == .android
            self.note("Game list restored, and any missing game files were put back from your library.")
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

    // MARK: Firmware

    var firmwareBackups: [URL] {
        let folder = library.appendingPathComponent("Firmware backups")
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return found.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private nonisolated func say(_ text: String) { Task { @MainActor in self.message = text } }
    private nonisolated func fraction(_ f: Double) { Task { @MainActor in self.progress = f } }

    func backUpFirmware() {
        if alreadyHave("Firmware backups") { return }
        let folder = library.appendingPathComponent("Firmware backups/\(Self.stamp()) [\(tag)]"), stop = stopFlag
        job("Preparing the firmware backup…") {
            try await Firmware.setUp(say: self.say)
            let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Reading the console's memory")
            defer { ProcessInfo.processInfo.endActivity(awake) }
            try await Self.background {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                self.say("Now: switch the console fully off, unplug it, then plug its cable into the Mac. Don't press anything.")
                let log = try Firmware.run(["rf", "flash.bin"], in: folder, progress: self.fraction, say: self.say, stop: { stop.stop })
                self.say("Checking the backup…")
                try Firmware.check(folder, log: log)
            }
            self.note("Firmware backup finished and checked. Unplug the console before switching it on.")
        }
    }

    func restoreFirmware(_ backup: URL) {
        let stop = stopFlag
        job("Preparing to restore the firmware…") {
            try await Firmware.setUp(say: self.say)
            let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Writing the console's memory")
            defer { ProcessInfo.processInfo.endActivity(awake) }
            try await Self.background {
                let args = try Firmware.restoreArguments(backup)
                self.say("Now: switch the console fully off, unplug it, then plug its cable into the Mac. Don't unplug until this says it finished.")
                let log = try Firmware.run(args, in: backup, progress: self.fraction, say: self.say, stop: { stop.stop })
                guard log.contains("Wrote flash.bin to sector"), !log.contains("Failed to write") else {
                    throw ArcadeError("The restore didn't finish. Don't switch the console on; run it again, and send Claude the firmware log.")
                }
            }
            self.note("Firmware restored from \(backup.lastPathComponent). Unplug the console and switch it on.")
        }
    }

    func copyFirmwareLog() {
        let logs = firmwareBackups.map { $0.appendingPathComponent("firmware-log.txt") }
        guard let text = logs.compactMap({ try? String(contentsOf: $0, encoding: .utf8) }).first else { note("There is no firmware log yet."); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(text.suffix(20000)), forType: .string)
        note("Firmware log copied.")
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
    // MARK: The console's launcher

    nonisolated static let factoryLauncher = "/system/vendor/operator/app/GameCenter_Launcher.apk"

    private nonisolated static func putBackFactory(_ adb: ADB, _ serial: String) throws {
        let reply = try adb.run(["-s", serial, "shell", "pm", "install", "-r", "-d", factoryLauncher])
        guard reply.contains("Success") else { throw ArcadeError("The console wouldn't put the original launcher back: \(reply)") }
    }

    /// The menu's process number, if it is running and in front. A crash loop changes the number.
    private nonisolated static func menuRunning(_ adb: ADB, _ serial: String) -> String? {
        guard let focus = try? adb.run(["-s", serial, "shell", "dumpsys window | grep mCurrentFocus"]),
              focus.contains(ADB.menuApp), !focus.contains("Error"),
              let ps = try? adb.run(["-s", serial, "shell", "ps | grep \(ADB.menuApp)"]) else { return nil }
        let words = ps.split(whereSeparator: \.isWhitespace)
        return words.count > 1 ? String(words[1]) : nil
    }

    /// Installs a changed launcher over the maker's one and puts the maker's back if it doesn't stay up.
    func installLauncher() {
        guard let adb = ADB.find() else { note("Install adb first."); return }
        let panel = NSOpenPanel()
        panel.message = "Choose the JoolzArcade launcher (an .apk file)"
        guard panel.runModal() == .OK, let file = panel.url, file.pathExtension.lowercased() == "apk" else { return }
        job("Installing the launcher. This takes a few minutes; keep the cable in…") {
            try await Self.background {
                let serial = try adb.console()
                guard try adb.run(["-s", serial, "shell", "pm", "path", "za.co.joolay.companion"]).contains("package:") else {
                    throw ArcadeError("Press Install companion first. The new launcher opens it.")
                }
                guard try adb.run(["-s", serial, "shell", "ls", Self.factoryLauncher]).trimmingCharacters(in: .whitespacesAndNewlines) == Self.factoryLauncher else {
                    throw ArcadeError("This console's original launcher isn't where it could be restored from, so nothing was changed.")
                }
                let reply = try adb.run(["-s", serial, "install", "-r", file.path])
                guard reply.contains("Success") else { throw ArcadeError("The console didn't accept it, so nothing changed: \(reply.suffix(300))") }
                _ = try? adb.run(["-s", serial, "shell", "am", "start", "-n", ADB.menuActivity])
                Thread.sleep(forTimeInterval: 25)
                let first = Self.menuRunning(adb, serial)
                Thread.sleep(forTimeInterval: 25)
                guard let first, Self.menuRunning(adb, serial) == first else {
                    try Self.putBackFactory(adb, serial)
                    throw ArcadeError("The new launcher didn't stay running, so the original was put back.")
                }
            }
            self.note("The new launcher is running. On the console, Wi-Fi settings now opens JoolzArcade.")
        }
    }

    func restoreLauncher() {
        let seen = companion, token = pairingToken, adb = ADB.find()
        job("Putting the original launcher back. This takes a few minutes…") {
            try await Self.background {
                if let adb, let serial = try? adb.console() {
                    try Self.putBackFactory(adb, serial)
                    _ = try? adb.run(["-s", serial, "shell", "am", "start", "-n", ADB.menuActivity])
                } else if let c = seen {
                    try WifiStore(host: c.host, port: c.port, token: token).restoreLauncher()
                } else { throw ArcadeError("Connect the console by cable or Wi-Fi companion first.") }
            }
            self.note("The original launcher is back.")
        }
    }

    /// Over Wi-Fi through the companion when it's there, otherwise over the cable.
    func reloadMenu() {
        let seen = companion, token = pairingToken, adb = ADB.find()
        guard seen != nil || adb != nil else { note("Connect the console by Wi-Fi companion or cable first."); return }
        job("Asking the console to re-read its card…") {
            let imported = try await Self.background { () -> Bool in
                let s: Store, restart: () throws -> Void
                if let c = seen, (try? WifiStore(host: c.host, port: c.port, token: token).info()) != nil {
                    let wifi = WifiStore(host: c.host, port: c.port, token: token)
                    s = wifi
                    restart = {
                        do { try wifi.reloadMenu() }
                        catch where error.localizedDescription.contains("unknown request") {
                            throw ArcadeError("The companion on the console is an older one. Press Install companion with the cable in.")
                        }
                    }
                } else {
                    guard let adb else { throw ArcadeError("The console didn't answer over Wi-Fi, and adb isn't installed for the cable.") }
                    let cable = AdbStore(adb: adb, serial: try adb.console())
                    s = cable
                    restart = {
                        let cleared = try cable.sh("pm clear \(ADB.menuApp)")
                        guard cleared.contains("Success") else { throw ArcadeError("The console refused to reset its menu: \(cleared)") }
                        _ = try cable.sh("am start -n \(ADB.menuActivity)")
                    }
                }
                guard try s.exists("gameconsole.db") else { throw ArcadeError("The console can't see a catalogue on its card. Put the edited card in the console first.") }
                // The menu deletes this marker every time it opens, so write it again just before the reset.
                // No force-stop first: the home screen would restart at once and use the marker up.
                let flag = Self.temp()
                try Data().write(to: flag)
                try s.put(flag, to: "gameconsole.db.state")
                try restart()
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

    // MARK: vamanOS (official firmware, by Nayam Amarshe, for a compatible R36S PS202 only)

    /// The installer's own confirmation prompt, waiting for a tap in the sheet. nil when nothing is pending.
    @Published var vamanConfirm: String?
    private var activeVamanGate: ConfirmGate?
    var vamanInstalled: Bool { VamanOS.installed(tag, in: library) }

    func confirmVaman() { activeVamanGate?.send(true) }
    func cancelVaman() { activeVamanGate?.send(false) }

    /// Called from the background thread the installer runs on; hops to the main actor to show the
    /// prompt, then blocks that background thread until the person taps Confirm or Cancel.
    nonisolated private func vamanPrompt(_ token: String, gate: ConfirmGate) -> Bool {
        Task { @MainActor in self.vamanConfirm = token }
        let approved = gate.wait()
        Task { @MainActor in self.vamanConfirm = nil }
        return approved
    }

    func updateToVamanOS() {
        guard let adb = ADB.find() else { note("Install adb first."); return }
        let tag = tag, lib = library, stop = stopFlag
        job("Checking this console works with vamanOS…") {
            let serial = try await Self.background { try adb.console() }
            let check = try await Self.background { VamanOS.compatible(adb, serial) }
            guard check.ok else {
                self.note("vamanOS only supports the R36S PS202, build PS202_00001. This console reports \(check.model) / \(check.build), so nothing was changed.")
                return
            }
            guard let python = VamanOS.python() else { self.note("Python 3 isn't installed on this Mac. Install it from python.org, then try again."); return }
            try await VamanOS.setUp(adb: adb.path, say: self.say)
            self.say("Reading the console (read-only, nothing is changed yet)…")
            _ = try await Self.background {
                try VamanOS.run(["doctor"], adb: adb.path, serial: serial, python: python, onPrompt: { _ in false }, say: self.say, stop: { stop.stop })
            }
            // vamanOS's own installer stages RetroArch's APK on the card before it lays out the
            // rest of its folders, so on a freshly-restored stock console the install fails
            // pushing to a "cache" folder that doesn't exist yet. Make the one empty folder it
            // will need a step later; nothing else about the installer changes.
            _ = try? await Self.background { try adb.run(["-s", serial, "shell", "mkdir", "-p", "/storage/sdcard1/ps202/cache"]) }
            self.say("Ready. Confirm in the dialog to start; keep the cable in and the Mac awake. The console reboots once and this can take a long while…")
            let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Installing vamanOS")
            defer { ProcessInfo.processInfo.endActivity(awake) }
            let gate = ConfirmGate(); self.activeVamanGate = gate
            _ = try await Self.background {
                try VamanOS.run(["install", "--boot-mode", "auto"], adb: adb.path, serial: serial, python: python,
                                onPrompt: { self.vamanPrompt($0, gate: gate) }, say: self.say, stop: { stop.stop })
            }
            self.activeVamanGate = nil
            self.say("Checking the finished install…")
            _ = try? await Self.background {
                try VamanOS.run(["verify"], adb: adb.path, serial: serial, python: python, onPrompt: { _ in false }, say: self.say, stop: { stop.stop })
            }
            VamanOS.markInstalled(tag, in: lib)
            self.setLayout(.vamanos)
            self.note("vamanOS is installed. The console now starts into EmulationStation.")
        }
    }

    /// Undoes only the boot-area/root change vamanOS made. EmulationStation, RetroArch and the other
    /// files it added stay on the card; there is no single command that removes those too.
    func restoreVamanBoot() {
        guard let adb = ADB.find() else { note("Install adb first."); return }
        let tag = tag, lib = library, stop = stopFlag
        job("Restoring the original boot area…") {
            let serial = try await Self.background { try adb.console() }
            guard let python = VamanOS.python() else { self.note("Python 3 isn't installed on this Mac. Install it from python.org, then try again."); return }
            try await VamanOS.setUp(adb: adb.path, say: self.say)
            let gate = ConfirmGate(); self.activeVamanGate = gate
            _ = try await Self.background {
                try VamanOS.run(["restore-boot"], adb: adb.path, serial: serial, python: python,
                                onPrompt: { self.vamanPrompt($0, gate: gate) }, say: self.say, stop: { stop.stop })
            }
            self.activeVamanGate = nil
            VamanOS.clearInstalled(tag, in: lib)
            self.note("The original boot area is back and root is removed. EmulationStation and the other files are still on the card; put your own launcher back if you want it.")
        }
    }

    func enableWifi() {
        guard let adb = ADB.find() else { note("Install adb first."); return }
        job("Switching on Wi-Fi control…") {
            let address = try await Self.background { () -> String in
                let serial = try adb.console()
                if serial.contains(":") { return serial }
                // netcfg shows the address the console has right now (a saved DHCP property can be out of date).
                let net = try adb.run(["-s", serial, "shell", "netcfg"])
                guard let bare = Self.wifiIP(net) else { throw ArcadeError("The console isn't on Wi-Fi right now. Connect it to your Wi-Fi and try again.") }
                _ = try adb.run(["-s", serial, "tcpip", "5555"])
                try Self.reach(bare, 5555)
                let ip = bare + ":5555"
                let reply = try adb.run(["connect", ip])
                guard reply.contains("connected") else { throw ArcadeError(reply) }
                return ip
            }
            self.wifiAddress = address
            self.note("Wi-Fi control is on at \(address). You can unplug the cable. It lasts until the console restarts.")
        }
    }

    /// Asks the console to switch Bluetooth on, then reports what its radio says.
    func testBluetooth() {
        guard let adb = ADB.find() else { note("Install adb first."); return }
        job("Testing Bluetooth. If the console asks, choose Yes or Allow…") {
            let result = try await Self.background { () -> String in
                let s = AdbStore(adb: adb, serial: try adb.console())
                _ = try s.sh("am start -a android.bluetooth.adapter.action.REQUEST_ENABLE")
                var status = ""
                for _ in 0..<15 {
                    Thread.sleep(forTimeInterval: 2)
                    status = try s.sh("dumpsys bluetooth_manager")
                    if status.contains("enabled: true") { break }
                }
                _ = try s.sh("am start -a android.settings.BLUETOOTH_SETTINGS")
                let lines = status.split(separator: "\n").prefix(8).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " | ")
                if status.contains("enabled: true") {
                    return "Bluetooth switched on, so the console has a working radio. Its Bluetooth screen is open: put a speaker or phone in pairing mode and see if it appears. (\(lines))"
                }
                return "Bluetooth didn't switch on. Either the request wasn't accepted on the console or there is no radio. (\(lines))"
            }
            self.note(result)
        }
    }

    // MARK: The Wi-Fi companion

    private var pairingToken: String {
        if let t = UserDefaults.standard.string(forKey: "pairing"), t.count >= 32 { return t }
        let t = (0..<32).map { _ in String(format: "%x", Int.random(in: 0..<16)) }.joined()
        UserDefaults.standard.set(t, forKey: "pairing")
        return t
    }

    /// Watches for the console announcing itself. It counts as offline after 12 quiet seconds.
    func watchForConsole() {
        Beacon.listen { host, port in
            Task { @MainActor in
                self.lastBeacon = Date()
                if self.companion?.host != host || self.companion?.port != port { self.companion = (host, port) }
            }
        }
        Task {
            while true {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if companion != nil && Date().timeIntervalSince(lastBeacon) > 12 { companion = nil }
            }
        }
    }

    func installCompanion() {
        guard let adb = ADB.find() else { note("Install adb first."); return }
        guard let apk = Bundle.main.url(forResource: "companion", withExtension: "apk") else { note("This copy of JoolzArcade has no companion app inside."); return }
        let token = pairingToken
        // The console keeps contacting these, so the Mac can always find it.
        let mac = Host.current().addresses.filter { $0.hasPrefix("192.168.") || $0.hasPrefix("10.") || $0.hasPrefix("172.") }.joined(separator: ",")
        job("Installing the companion on the console…") {
            try await Self.background {
                let serial = try adb.console()
                _ = try? adb.run(["-s", serial, "uninstall", "za.co.joolay.companion"])
                let reply = try adb.run(["-s", serial, "install", apk.path])
                guard reply.contains("Success") else { throw ArcadeError("The console wouldn't install it: \(reply)") }
                _ = try adb.run(["-s", serial, "shell", "am", "start", "-n", "za.co.joolay.companion/.MainActivity", "-e", "token", token,
                                 "-e", "mac", mac.isEmpty ? "none" : mac])
            }
            self.note("Companion installed and started. The console's screen says whether the card can be written over Wi-Fi.")
        }
    }

    /// Tries the companion link and, with the cable in, asks the console what it is doing. The result is copied.
    func checkWifi() {
        let seen = companion, token = pairingToken, version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        job("Checking the Wi-Fi link…") {
            let report = await Task.detached { () -> String in
                var lines = ["JoolzArcade \(version) Wi-Fi check",
                             "Mac: " + Host.current().addresses.filter { $0.contains(".") && !$0.hasPrefix("127.") }.joined(separator: ", ")]
                if let c = seen {
                    lines.append("Console announces itself at \(c.host):\(c.port)")
                    do {
                        let info = try WifiStore(host: c.host, port: c.port, token: token).info()
                        lines.append("Link works. Companion \(info.version), card writable: \(info.writable)")
                    } catch { lines.append("Link failed: \(error.localizedDescription)") }
                } else { lines.append("No announcement from the console.") }
                if let adb = ADB.find(), let serial = try? adb.console() {
                    for command in ["dumpsys package za.co.joolay.companion | grep versionName", "netstat | grep 4785",
                                    "ps | grep joolay", "logcat -d -t 60 -s joolzarcade AndroidRuntime"] {
                        let reply = (try? adb.run(["-s", serial, "shell", command])) ?? "(failed)"
                        lines.append("$ \(command)\n\(reply.suffix(3000))")
                    }
                    // Can the console reach the Mac? And does that let the Mac find the console?
                    let mine = Host.current().addresses.filter { $0.hasPrefix("192.168.") || $0.hasPrefix("10.") || $0.hasPrefix("172.") }
                    for address in mine {
                        let reply = (try? adb.run(["-s", serial, "shell", "ping -c 3 -W 2 \(address)"])) ?? "(failed)"
                        lines.append("$ console: ping \(address)\n\(reply.suffix(600))")
                    }
                    if let c = seen {
                        do {
                            _ = try WifiStore(host: c.host, port: c.port, token: token).info()
                            lines.append("Second try: link works.")
                        } catch { lines.append("Second try failed: \(error.localizedDescription)") }
                    }
                } else { lines.append("No cable connected, so the console itself wasn't asked.") }
                if let c = seen {
                    for (path, args) in [("/sbin/ping", ["-c", "3", "-t", "5", c.host]), ("/usr/sbin/arp", ["-n", c.host]), ("/sbin/route", ["-n", "get", c.host])] {
                        let reply = (try? shell(path, args))?.out ?? "(failed)"
                        lines.append("$ mac: \((path as NSString).lastPathComponent) \(args.joined(separator: " "))\n\(reply.suffix(600))")
                    }
                }
                return lines.joined(separator: "\n")
            }.value
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)
            self.log.append(report)
            self.note("Wi-Fi check copied. Paste it to Claude. " + (report.split(separator: "\n").first { $0.hasPrefix("Link") }.map(String.init) ?? ""))
        }
    }

    func removeCompanion() {
        guard let adb = ADB.find() else { note("Install adb first."); return }
        job("Removing the companion from the console…") {
            try await Self.background {
                let serial = try adb.console()
                let installed = try adb.run(["-s", serial, "shell", "pm", "path", "za.co.joolay.companion"])
                guard installed.contains("package:") else { throw ArcadeError("The companion isn't installed on this console.") }
                let reply = try adb.run(["-s", serial, "uninstall", "za.co.joolay.companion"])
                guard reply.contains("Success") else { throw ArcadeError("The console wouldn't remove it: \(reply)") }
            }
            self.companion = nil
            self.note("Companion removed from the console.")
        }
    }

    func openOverWifi() {
        guard let c = companion else { note("The console isn't announcing itself. Check it's awake and on your Wi-Fi."); return }
        let s = WifiStore(host: c.host, port: c.port, token: pairingToken)
        job("Connecting to the console over Wi-Fi…") {
            let (info, crash) = try await Self.background { (try s.info(), try s.crashReport()) }
            if !crash.isEmpty { self.log.append("Companion crash report:\n" + crash) }
            try await self.load(s, .android)
            var text = "\(self.games.count) games loaded over Wi-Fi."
            if !info.writable { text += " The console doesn't allow the companion to write to its card, so save changes with the card or cable." }
            if info.version != (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") { text += " The companion is version \(info.version): install it again by cable to update it." }
            if !crash.isEmpty { text += " The companion had crashed; Settings → Copy activity log has the report." }
            self.note(text)
        }
    }

    // MARK: Support files and the console's storage

    func supportItems(_ folder: String) -> [Support.Item] {
        _ = artVersion   // refreshes the list after a change
        guard let card = (store as? CardStore)?.root else { return [] }
        let games: Set<String> = loadedLayout == .easyroms ? Set(Cards.systemFolders(card).values) : loadedLayout == .gamestick ? ["game"] : ["roms"]
        return Support.list(card, folder, games: games)
    }

    private func supportJob(_ title: String, _ done: String, _ work: @escaping (URL, URL) throws -> Void) {
        guard let card = (store as? CardStore)?.root else { note("Put the card in your Mac and open it first."); return }
        let keep = library.appendingPathComponent("Removed/\(Self.stamp())")
        job(title) {
            defer { self.artVersion += 1 }
            try await Self.background { try work(card, keep) }
            self.note(done)
        }
    }

    func addSupportFiles(_ folder: String) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "Choose files to put in \(folder). A file with the same name is replaced, and the old one is kept."
        guard panel.runModal() == .OK else { return }
        let files = panel.urls
        supportJob("Copying to the card…", "\(files.count) files are on the card.") { card, keep in
            try Support.add(files, to: folder, card: card, keep: keep)
        }
    }

    func removeSupport(_ rel: String) {
        supportJob("Removing \(rel)…", "Removed. A copy is in your library under Removed.") { card, keep in
            try Support.remove(rel, card: card, keep: keep)
        }
    }

    func copySupport(_ rel: String) {
        let to = library.appendingPathComponent("Support files/\(rel)")
        supportJob("Copying \(rel)…", "Copied to your library under Support files.") { card, _ in
            try Support.copyTree(card.appendingPathComponent(rel), to)
        }
    }

    var consoleBackups: [URL] {
        let folder = library.appendingPathComponent("Console backups")
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return found.filter { $0.pathExtension != "unfinished" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func backUpConsole() {
        guard let adb = ADB.find() else { note("Install adb first."); return }
        if alreadyHave("Console backups") { return }
        let folder = library.appendingPathComponent("Console backups/\(Self.stamp()) [\(tag)]")
        job("Backing up the console's storage and apps…") {
            try await Self.background {
                try Support.backUpConsole(AdbStore(adb: adb, serial: try adb.console()), to: folder)
            }
            self.note("Console backed up.")
        }
    }

    func restoreConsole(_ backup: URL) {
        guard let adb = ADB.find() else { note("Install adb first."); return }
        job("Copying files back to the console…") {
            let count = try await Self.background {
                try Support.restoreConsole(AdbStore(adb: adb, serial: try adb.console()), from: backup, progress: self.report)
            }
            self.note("\(count) files copied back to the console.")
        }
    }

    func screenshot() {
        guard let adb = ADB.find() else { note("Install adb first."); return }
        let folder = library.appendingPathComponent("Screenshots")
        let file = folder.appendingPathComponent("console \(Self.stamp()).png")
        job("Taking a screenshot of the console…") {
            try await Self.background {
                let serial = try adb.console()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                _ = try adb.run(["-s", serial, "shell", "screencap", "-p", "/sdcard/joolzarcade-screen.png"])
                _ = try adb.run(["-s", serial, "pull", "/sdcard/joolzarcade-screen.png", file.path])
                _ = try adb.run(["-s", serial, "shell", "rm", "/sdcard/joolzarcade-screen.png"])
                guard FileManager.default.fileExists(atPath: file.path) else { throw ArcadeError("The console didn't send a screenshot.") }
            }
            NSWorkspace.shared.open(file)
            self.note("Screenshot saved in \(folder.path).")
        }
    }

    /// The console's Wi-Fi address from Android's `netcfg` listing.
    nonisolated static func wifiIP(_ netcfg: String) -> String? {
        for line in netcfg.split(whereSeparator: \.isNewline) {
            let f = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard f.count > 2, f[0] == "wlan0", f[1] == "UP" else { continue }
            let ip = String(f[2].prefix { $0 != "/" })
            if ip != "0.0.0.0" { return ip }
        }
        return nil
    }

    /// Fails within seconds, with the likely reasons, instead of waiting for adb's long timeout.
    nonisolated private static func reach(_ ip: String, _ port: Int) throws {
        for attempt in 1...3 {
            if try shell("/usr/bin/nc", ["-z", "-G", "3", ip, String(port)]).code == 0 { return }
            if attempt < 3 { Thread.sleep(forTimeInterval: 1) }
        }
        let mine = Host.current().addresses.filter { $0.contains(".") && !$0.hasPrefix("127.") }.joined(separator: ", ")
        throw ArcadeError("Wireless debugging is off or unreachable (it switches off when the console restarts). To manage games, use the Wi-Fi companion instead. Your Mac can't reach the console at \(ip). Your Mac's address: \(mine). Check they're on the same network, Local Network is allowed for JoolzArcade, and Tailscale isn't using an exit node. The USB cable still works.")
    }

    func connectWifi() {
        guard let adb = ADB.find(), !wifiAddress.isEmpty else { note("Enter the console's address first."); return }
        let address = wifiAddress.contains(":") ? wifiAddress : wifiAddress + ":5555"
        job("Connecting to \(address)…") {
            let reply = try await Self.background { () -> String in
                let parts = address.split(separator: ":")
                try Self.reach(String(parts[0]), Int(parts.last ?? "") ?? 5555)
                return try adb.run(["connect", address])
            }
            guard reply.contains("connected") else { throw ArcadeError("\(reply). If the console restarted, plug it in once and switch Wi-Fi control on again.") }
            try await self.load(AdbStore(adb: adb, serial: address), .android)
        }
    }
}

/// Lets a long copy be stopped from the window.
final class StopFlag: @unchecked Sendable { var stop = false }

/// Used by the build: saves a picture of the window, so the look can be checked.
enum Snapshot {
    @MainActor static func take(_ file: String) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.isVisible }), let view = window.contentView else { return }
        window.setContentSize(NSSize(width: 1280, height: 860))
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
    }
}
