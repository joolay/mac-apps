import Foundation

/// Backups and the game library: everything needed to undo a change.
enum Vault {
    typealias Progress = (Int, Int) -> Void
    private static var fm: FileManager { .default }
    private static let skipped: Set<String> = ["LOST.DIR", "System Volume Information"]

    static func size(_ url: URL) -> Int? { (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue }

    /// Every ordinary file under a folder, as paths relative to it. Mac housekeeping files are left out.
    static func files(in root: URL) throws -> [String] {
        guard let walker = fm.enumerator(atPath: root.path) else { throw ArcadeError("Couldn't read \(root.path).") }
        var out: [String] = []
        while let rel = walker.nextObject() as? String {
            let name = (rel as NSString).lastPathComponent
            if walker.fileAttributes?[.type] as? FileAttributeType == .typeDirectory {
                if skipped.contains(name) || name.hasPrefix(".") { walker.skipDescendants() }
            } else if !name.hasPrefix(".") { out.append(rel) }
        }
        return out
    }

    /// Copies one file through a temporary name, so a half-finished copy is never mistaken for a good one.
    private static func copy(_ from: URL, _ to: URL) throws {
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = to.appendingPathExtension("part")
        try Files.copy(from, temp)
        if fm.fileExists(atPath: to.path) { try Files.remove(to) }
        try fm.moveItem(at: temp, to: to)
    }

    static func freeSpace(at url: URL) -> Int {
        var folder = url
        while !fm.fileExists(atPath: folder.path) && folder.path != "/" { folder.deleteLastPathComponent() }
        return (try? fm.attributesOfFileSystem(forPath: folder.path)[.systemFreeSize] as? NSNumber)?.intValue ?? Int.max
    }

    /// Full copy of the card. It only gets its final name once every file has arrived.
    static func backUpCard(_ card: URL, to folder: URL, progress: Progress, stop: () -> Bool) throws {
        let list = try files(in: card)
        let needed = list.reduce(0) { $0 + (size(card.appendingPathComponent($1)) ?? 0) }
        guard freeSpace(at: folder) > needed + 500_000_000 else {
            throw ArcadeError("Not enough space: the card holds \(needed / 1_000_000_000) GB. Move the library to a bigger drive in Settings.")
        }
        let partial = folder.appendingPathExtension("unfinished")
        // Carry on from a backup that was interrupted, so nothing is copied twice.
        let others = (try? fm.contentsOfDirectory(at: folder.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        if let old = others.filter({ $0.pathExtension == "unfinished" }).max(by: { $0.lastPathComponent < $1.lastPathComponent }), !fm.fileExists(atPath: partial.path) {
            try fm.moveItem(at: old, to: partial)
        }
        for leftover in (try? files(in: partial))?.filter({ $0.hasSuffix(".part") }) ?? [] { try Files.remove(partial.appendingPathComponent(leftover)) }
        for (i, rel) in list.enumerated() {
            if stop() { throw ArcadeError("Backup stopped. The unfinished copy is not used.") }
            let to = partial.appendingPathComponent(rel)
            if size(to) != size(card.appendingPathComponent(rel)) { try copy(card.appendingPathComponent(rel), to) }
            progress(i + 1, list.count)
        }
        try fm.moveItem(at: partial, to: folder)
    }

    /// Backups that were stopped or hit an error: half-made card and console copies, and firmware copies never checked.
    static func failedBackups(in library: URL) -> [URL] {
        func inside(_ name: String) -> [URL] {
            let folder = library.appendingPathComponent(name)
            return (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        }
        let halfMade = (inside("Card backups") + inside("Console backups")).filter { $0.pathExtension == "unfinished" }
        return halfMade + inside("Firmware backups").filter { !Firmware.complete($0) }
    }

    /// Successful backups of one kind, oldest (the original) first.
    static func goodBackups(_ kind: String, in library: URL) -> [URL] {
        let found = (try? FileManager.default.contentsOfDirectory(at: library.appendingPathComponent(kind), includingPropertiesForKeys: nil,
                                                                  options: .skipsHiddenFiles)) ?? []
        let good = found.filter {
            switch kind {
            case "Backups": return $0.pathExtension == "db"
            case "Firmware backups": return Firmware.complete($0)
            default: return $0.pathExtension != "unfinished"
            }
        }
        return good.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The device a backup came from, written in its name as "[…]". Older backups have none and are all from the PS202.
    static func device(of backup: URL) -> String {
        let name = backup.lastPathComponent
        guard let open = name.lastIndex(of: "["), let close = name.lastIndex(of: "]"), open < close else { return "PS202" }
        return String(name[name.index(after: open)..<close])
    }

    /// Everything but each device's original of each kind.
    static func extraBackups(in library: URL) -> [URL] {
        ["Backups", "Card backups", "Console backups", "Firmware backups"].flatMap { kind in
            Dictionary(grouping: goodBackups(kind, in: library), by: device).sorted { $0.key < $1.key }.flatMap { $0.value.dropFirst() }
        }
    }

    static func hasOriginal(_ kind: String, device wanted: String, in library: URL) -> Bool {
        goodBackups(kind, in: library).contains { device(of: $0) == wanted }
    }

    /// Puts back every file from a full backup that is missing or different on the card. Never deletes anything.
    static func putBack(_ backup: URL, to card: URL, progress: Progress) throws -> Int {
        let list = try files(in: backup)
        var restored = 0
        for (i, rel) in list.enumerated() {
            let from = backup.appendingPathComponent(rel), to = card.appendingPathComponent(rel)
            if size(from) != size(to) || (rel.hasSuffix(".db") && !fm.contentsEqual(atPath: from.path, andPath: to.path)) {
                try copy(from, to)
                restored += 1
            }
            progress(i + 1, list.count)
        }
        return restored
    }

    static func artwork(system: String, path: String) -> String {
        let file = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return "roms/\(system)/images/\(file).png"
    }
    /// Where the card keeps a game's picture: in "images" beside the game.
    static func artwork(_ g: Game) -> String {
        let file = ((g.path as NSString).lastPathComponent as NSString).deletingPathExtension
        return (g.path as NSString).deletingLastPathComponent + "/images/\(file).png"
    }

    // MARK: The library
    // One copy of each game's contents is kept. library.json remembers which library file belongs to each
    // console's path, so games from different consoles never overwrite each other.

    static func index(_ folder: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("library.json")) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    /// The names games had on the device they came from.
    static func titles(_ folder: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("titles.json")) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    static func saveTitles(_ titles: [String: String], _ folder: URL) throws {
        try JSONEncoder().encode(titles).write(to: folder.appendingPathComponent("titles.json"), options: .atomic)
    }

    static func key(_ console: String, _ path: String) -> String { "\(console)/\(path)" }

    /// The library file that holds this console's game, if there is one.
    static func libraryPath(_ g: Game, console: String, in folder: URL, index: [String: String]) -> String? {
        guard let rel = index[key(console, g.path)], fm.fileExists(atPath: folder.appendingPathComponent(rel).path) else { return nil }
        return rel
    }

    /// A file of the same system with exactly the same contents, whatever its name.
    static func twin(of file: URL, in systemFolder: URL) -> URL? {
        guard let wanted = size(file), let names = try? fm.contentsOfDirectory(atPath: systemFolder.path) else { return nil }
        return names.sorted().filter { !$0.hasPrefix(".") && !$0.hasSuffix(".part") }
            .map { systemFolder.appendingPathComponent($0) }
            .first { $0 != file && size($0) == wanted && fm.contentsEqual(atPath: $0.path, andPath: file.path) }
    }

    /// "x.zip", then "x (2).zip" and so on: the first name not taken.
    static func freeName(_ url: URL) -> URL {
        var result = url, n = 2
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        while fm.fileExists(atPath: result.path) {
            result = url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        return result
    }

    struct CopyResult { var copied = 0, already = 0, duplicates = 0, renamed = 0, missing = 0 }

    /// Copies games and their artwork from the card or console into the library. The source is not changed.
    static func copyToLibrary(_ games: [Game], from store: Store, console: String, into folder: URL,
                              progress: Progress, stop: () -> Bool) throws -> CopyResult {
        var result = CopyResult(), known = index(folder), names = titles(folder)
        // Library files by size for each system, listed once, so that looking for duplicates stays quick.
        var bySize: [String: [Int: [URL]]] = [:]
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        func save() throws { try JSONEncoder().encode(known).write(to: folder.appendingPathComponent("library.json"), options: .atomic) }
        defer { try? save(); try? saveTitles(names, folder) }
        for (i, g) in games.enumerated() {
            if stop() { break }
            defer { progress(i + 1, games.count) }
            var rel = libraryPath(g, console: console, in: folder, index: known)
            // In a card reader we can cheaply notice that the file on the card has since changed.
            if let have = rel, let card = store as? CardStore, card.exists(g.path),
               size(card.root.appendingPathComponent(g.path)) != size(folder.appendingPathComponent(have)) { rel = nil }
            if rel != nil {
                result.already += 1
            } else {
                guard try store.exists(g.path) else { result.missing += 1; continue }
                var to = folder.appendingPathComponent(g.shelfPath)
                let systemFolder = to.deletingLastPathComponent()
                try fm.createDirectory(at: systemFolder, withIntermediateDirectories: true)
                let temp = to.appendingPathExtension("part")
                if fm.fileExists(atPath: temp.path) { try Files.remove(temp) }
                try store.get(g.path, to: temp)
                let system = systemFolder.path
                if bySize[system] == nil {
                    var found: [Int: [URL]] = [:]
                    for name in try fm.contentsOfDirectory(atPath: system).sorted() where !name.hasPrefix(".") && !name.hasSuffix(".part") {
                        let url = systemFolder.appendingPathComponent(name)
                        if let s = size(url) { found[s, default: []].append(url) }
                    }
                    bySize[system] = found
                }
                let length = size(temp) ?? -1
                if fm.fileExists(atPath: to.path) && fm.contentsEqual(atPath: to.path, andPath: temp.path) {
                    try fm.removeItem(at: temp); result.already += 1
                } else if let same = bySize[system]?[length]?.first(where: { fm.contentsEqual(atPath: $0.path, andPath: temp.path) }) {
                    try fm.removeItem(at: temp); to = same; result.duplicates += 1
                } else {
                    if fm.fileExists(atPath: to.path) { to = freeName(to); result.renamed += 1 }
                    try fm.moveItem(at: temp, to: to)
                    result.copied += 1
                    bySize[system]?[length, default: []].append(to)
                }
                rel = (g.shelfPath as NSString).deletingLastPathComponent + "/" + to.lastPathComponent
                known[key(console, g.path)] = rel
                if i % 50 == 0 { try save() }
            }
            if names[rel!] == nil { names[rel!] = g.name }
            // Artwork follows the library file's name and is never overwritten.
            let art = artwork(g), artTo = folder.appendingPathComponent(artwork(system: g.system, path: rel!))
            if !fm.fileExists(atPath: artTo.path), try store.exists(art) {
                try fm.createDirectory(at: artTo.deletingLastPathComponent(), withIntermediateDirectories: true)
                try store.get(art, to: artTo)
            }
        }
        return result
    }

    /// Adds the games from finished card backups to the library, oldest first, each backup once.
    static func importBackups(_ backups: [URL], console: String, into folder: URL,
                              progress: Progress, stop: () -> Bool) throws -> CopyResult {
        let record = folder.appendingPathComponent("imported.json")
        var done = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: record))) ?? []
        var total = CopyResult()
        for backup in backups.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where !done.contains(backup.lastPathComponent) {
            guard let layout = Layout.detect(backup) else { continue }
            var store = CardStore(root: backup)
            store.clone = true
            let r = try copyToLibrary(try Cards.load(store, layout).0, from: store, console: console, into: folder, progress: progress, stop: stop)
            total.copied += r.copied; total.already += r.already; total.duplicates += r.duplicates
            total.renamed += r.renamed; total.missing += r.missing
            if stop() { break }
            done.append(backup.lastPathComponent)
            try JSONEncoder().encode(done).write(to: record, options: .atomic)
        }
        return total
    }

    /// Returns files that the catalogue lists but the card has lost, from copies kept on the Mac.
    static func replaceMissing(_ games: [Game], on store: Store, console: String, library: URL, folders: [URL]) throws -> Int {
        var count = 0
        let known = index(library)
        for g in games {
            let mapped = libraryPath(g, console: console, in: library, index: known)
            for (rel, own) in [(g.path, mapped), (artwork(g), mapped.map { artwork(system: g.system, path: $0) })] {
                var sources = folders.map { $0.appendingPathComponent(rel) }
                if let own { sources.insert(library.appendingPathComponent(own), at: 0) }
                guard let source = sources.first(where: { fm.fileExists(atPath: $0.path) }) else { continue }
                if try !store.exists(rel) { try store.put(source, to: rel); count += 1 }
            }
        }
        return count
    }
}
