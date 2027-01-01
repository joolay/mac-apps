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
        try? fm.removeItem(at: temp)
        try fm.copyItem(at: from, to: temp)
        if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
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
        for (i, rel) in list.enumerated() {
            if stop() { throw ArcadeError("Backup stopped. The unfinished copy is not used.") }
            let to = partial.appendingPathComponent(rel)
            if size(to) != size(card.appendingPathComponent(rel)) { try copy(card.appendingPathComponent(rel), to) }
            progress(i + 1, list.count)
        }
        try fm.moveItem(at: partial, to: folder)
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

    static func artwork(_ g: Game) -> String {
        let file = ((g.path as NSString).lastPathComponent as NSString).deletingPathExtension
        return "roms/\(g.system)/images/\(file).png"
    }

    /// Copies games and their artwork from the card or console into the library. The source is not changed.
    static func copyToLibrary(_ games: [Game], from store: Store, into folder: URL, progress: Progress, stop: () -> Bool) throws -> (copied: Int, missing: Int) {
        var copied = 0, missing = 0
        for (i, g) in games.enumerated() {
            if stop() { break }
            let to = folder.appendingPathComponent(g.path)
            if !fm.fileExists(atPath: to.path) {
                if try store.exists(g.path) {
                    try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let temp = to.appendingPathExtension("part")
                    try store.get(g.path, to: temp)
                    try fm.moveItem(at: temp, to: to)
                    copied += 1
                } else { missing += 1 }
            }
            let art = artwork(g), artTo = folder.appendingPathComponent(art)
            if !fm.fileExists(atPath: artTo.path), try store.exists(art) {
                try fm.createDirectory(at: artTo.deletingLastPathComponent(), withIntermediateDirectories: true)
                try store.get(art, to: artTo)
            }
            progress(i + 1, games.count)
        }
        return (copied, missing)
    }

    /// Returns files that the catalogue lists but the card has lost, from copies kept on the Mac.
    static func replaceMissing(_ games: [Game], on store: Store, from folders: [URL]) throws -> Int {
        var count = 0
        for g in games {
            for rel in [g.path, artwork(g)] {
                guard let source = folders.map({ $0.appendingPathComponent(rel) }).first(where: { fm.fileExists(atPath: $0.path) }) else { continue }
                if try !store.exists(rel) { try store.put(source, to: rel); count += 1 }
            }
        }
        return count
    }
}
