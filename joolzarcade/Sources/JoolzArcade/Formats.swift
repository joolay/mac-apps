import CryptoKit
import Foundation

/// Reads the games from a card, whichever way its console keeps them.
enum Cards {
    /// A number for a game that has none of its own, the same every time.
    static func id(_ path: String) -> Int {
        var h: UInt64 = 1_469_598_103_934_665_603
        for byte in path.utf8 { h = (h ^ UInt64(byte)) &* 1_099_511_628_211 }
        return Int(h >> 1)
    }

    private static func temp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("ja-\(UUID().uuidString).db") }
    static func hash(_ url: URL) throws -> String { SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined() }

    /// The games and a fingerprint of the list they came from (empty where there is no list).
    static func load(_ store: Store, _ layout: Layout) throws -> ([Game], String) {
        if let list = layout.listFile {
            guard try store.exists(list) else { throw ArcadeError("There is no \(list) here. Is this the right card?") }
            let local = temp()
            try store.get(list, to: local)
            return (layout == .android ? try Catalog.load(local) : try stick(local), try hash(local))
        }
        guard let root = (store as? CardStore)?.root else { throw ArcadeError("This device's games are read with its card in the Mac.") }
        // vamanOS nests the system folders one level under roms/, instead of at the card's root.
        return (try folders(layout == .vamanos ? root.appendingPathComponent("roms") : root), "")
    }

    /// The games in a saved copy of a game list.
    static func list(_ file: URL, _ layout: Layout) throws -> [Game] {
        let local = temp()
        try Files.copy(file, local)
        return layout == .android ? try Catalog.load(local) : try stick(local)
    }

    private static func stick(_ url: URL) throws -> [Game] {
        let db = try Database(url)
        return try db.rows("""
            SELECT g.gameid, g.game || g.suffix, g.timer, e.en_title, z.zh_title FROM tbl_game g
            LEFT JOIN tbl_en e ON e.en_id = g.en_id LEFT JOIN tbl_zh z ON z.zh_id = g.zh_id
            """).map { r in
            let folder = r[2].replacingOccurrences(of: "/sdcard/", with: "")
            return Game(id: Int(r[0]) ?? 0, system: Layout.system((folder as NSString).lastPathComponent),
                        name: r[3].isEmpty ? (r[1] as NSString).deletingPathExtension : r[3], chinese: r[4],
                        path: folder + "/" + r[1], typeID: 0, runner: "")
        }.sorted { ($0.system, $0.name.lowercased()) < ($1.system, $1.name.lowercased()) }
    }

    static func removeFromStick(_ url: URL, ids: Set<Int>) throws {
        let db = try Database(url)
        try db.run("BEGIN")
        for id in ids { try db.run("DELETE FROM tbl_game WHERE gameid = ?", [id]) }
        try db.run("COMMIT")
        guard try db.rows("PRAGMA quick_check").first?.first == "ok" else { throw ArcadeError("The edited game list failed its check. Nothing was changed.") }
    }

    private static let notGames: Set<String> = ["txt", "xml", "cfg", "srm", "sav", "state", "auto", "png", "jpg", "jpeg", "mp4", "db", "dat", "bak", "part", "new", "opt", "log", "ini", "pdf"]

    /// The system folders at the top of an EASYROMS card, by library system name.
    static func systemFolders(_ root: URL) -> [String: String] {
        var out: [String: String] = [:]
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted() where Layout.systems[name.lowercased()] != nil {
            if out[Layout.system(name)] == nil { out[Layout.system(name)] = name }
        }
        return out
    }

    /// The names an EASYROMS console shows, from a folder's gamelist.xml if it has one.
    private static func titles(_ folder: URL) -> [String: String] {
        guard let xml = try? XMLDocument(contentsOf: folder.appendingPathComponent("gamelist.xml")) else { return [:] }
        var out: [String: String] = [:]
        for game in (try? xml.nodes(forXPath: "//game")) ?? [] {
            guard let e = game as? XMLElement, let path = e.elements(forName: "path").first?.stringValue,
                  let name = e.elements(forName: "name").first?.stringValue else { continue }
            out[(path as NSString).lastPathComponent] = name
        }
        return out
    }

    private static func folders(_ root: URL) throws -> [Game] {
        let fm = FileManager.default
        var out: [Game] = []
        for name in ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).sorted() where Layout.systems[name.lowercased()] != nil {
            let folder = root.appendingPathComponent(name)
            let files = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
            let names = titles(folder)
            for file in files.sorted() {
                var isFolder: ObjCBool = false
                let ext = (file as NSString).pathExtension.lowercased()
                guard !ext.isEmpty, !notGames.contains(ext), fm.fileExists(atPath: folder.appendingPathComponent(file).path, isDirectory: &isFolder),
                      !isFolder.boolValue, !(ext == "bin" && cue(for: file, in: files) != nil) else { continue }
                let path = name + "/" + file
                out.append(Game(id: id(path), system: Layout.system(name), name: names[file] ?? (file as NSString).deletingPathExtension,
                                chinese: "", path: path, typeID: 0, runner: ""))
            }
        }
        return out
    }

    /// The disc sheet a track file belongs to.
    private static func cue(for file: String, in files: [String]) -> String? {
        files.first { $0.lowercased().hasSuffix(".cue") && file.hasPrefix(($0 as NSString).deletingPathExtension) }
    }

    /// The other files that make up a game (a disc's tracks).
    static func companions(_ path: String, root: URL) -> [String] {
        guard path.lowercased().hasSuffix(".cue") else { return [] }
        let folder = (path as NSString).deletingLastPathComponent
        let files = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)) ?? []
        return files.filter { $0.lowercased().hasSuffix(".bin") && cue(for: $0, in: files) == (path as NSString).lastPathComponent }
            .map { folder + "/" + $0 }
    }

    /// Everything in the library, whatever device it came from.
    static func library(_ folder: URL, titles: [String: String]) -> [Game] {
        let fm = FileManager.default
        var out: [Game] = []
        let roms = folder.appendingPathComponent("roms")
        for system in ((try? fm.contentsOfDirectory(atPath: roms.path)) ?? []).sorted() {
            let dir = roms.appendingPathComponent(system)
            let files = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }
            for file in files {
                var isFolder: ObjCBool = false
                let ext = (file as NSString).pathExtension.lowercased()
                guard !notGames.subtracting(["dat"]).contains(ext), fm.fileExists(atPath: dir.appendingPathComponent(file).path, isDirectory: &isFolder),
                      !isFolder.boolValue, !(ext == "bin" && cue(for: file, in: files) != nil) else { continue }
                let path = "roms/\(system)/\(file)"
                out.append(Game(id: id(path), system: system, name: titles[path] ?? (file as NSString).deletingPathExtension,
                                chinese: "", path: path, typeID: 0, runner: ""))
            }
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
