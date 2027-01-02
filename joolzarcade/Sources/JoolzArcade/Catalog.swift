import Foundation
import SQLite3

/// The PS202 menu catalogue (gameconsole.db, table game_data_bean).
/// Names this console in the library index. Each new console type gets its own.
let ps202 = "ps202"

struct Game: Identifiable, Hashable {
    let id: Int
    let system: String
    let name: String
    let chinese: String
    let path: String     // relative to the card, e.g. roms/nes/x.zip
    let typeID: Int
    let runner: String   // "timer" column: which emulator the menu starts

    /// Where the library keeps it: one folder per system, whatever the console calls its own.
    var shelfPath: String { path.hasPrefix("roms/") ? path : "roms/\(system)/\((path as NSString).lastPathComponent)" }
}

struct Addition: Identifiable, Hashable {
    let id = UUID()
    let source: URL
    var system: String
    var name: String
    var file: String { source.lastPathComponent }
    var base: String { (file as NSString).deletingPathExtension }
    /// The folder on the card it goes into.
    var folder = ""
    var path: String { (folder.isEmpty ? "roms/\(system)" : folder) + "/" + file }
    var art: URL?    // a picture to use instead of the one beside the file
    var image: URL? {
        if let art { return art }
        let beside = source.deletingPathExtension().appendingPathExtension("png")
        let filed = source.deletingLastPathComponent().appendingPathComponent("images/\(base).png")
        return [beside, filed].first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

struct ArcadeError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

final class Database {
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(_ url: URL, create: Bool = false) throws {
        let flags = SQLITE_OPEN_READWRITE | (create ? SQLITE_OPEN_CREATE : 0)
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else { throw ArcadeError("Couldn't open the catalogue at \(url.path).") }
    }
    deinit { sqlite3_close_v2(db) }

    func run(_ sql: String, _ values: [Any?] = []) throws { _ = try rows(sql, values) }

    func rows(_ sql: String, _ values: [Any?] = []) throws -> [[String]] {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { throw fail() }
        defer { sqlite3_finalize(st) }
        for (i, value) in values.enumerated() {
            let n = Int32(i + 1)
            switch value {
            case let v as Int: sqlite3_bind_int64(st, n, Int64(v))
            case let v as String: sqlite3_bind_text(st, n, v, -1, transient)
            default: sqlite3_bind_null(st, n)
            }
        }
        var out: [[String]] = []
        while true {
            let code = sqlite3_step(st)
            if code == SQLITE_DONE { return out }
            guard code == SQLITE_ROW else { throw fail() }
            out.append((0..<sqlite3_column_count(st)).map { c in sqlite3_column_text(st, c).map { String(cString: $0) } ?? "" })
        }
    }

    private func fail() -> ArcadeError { ArcadeError("Catalogue error: \(String(cString: sqlite3_errmsg(db)))") }
}

enum Catalog {
    static func load(_ url: URL) throws -> [Game] {
        let db = try Database(url)
        return try db.rows("SELECT game_id, game_type_name, en_US, zh_CN, game_details_path, game_type_id, timer FROM game_data_bean ORDER BY game_type_name, en_US COLLATE NOCASE")
            .map { Game(id: Int($0[0]) ?? 0, system: $0[1], name: $0[2], chinese: $0[3], path: $0[4], typeID: Int($0[5]) ?? 0, runner: $0[6]) }
    }

    /// Edits a local copy of the catalogue in one transaction, then checks it.
    static func apply(to url: URL, removing ids: Set<Int>, adding: [Addition]) throws {
        let games = try load(url)
        let db = try Database(url)
        try db.run("BEGIN")
        for id in ids {
            try db.run("DELETE FROM game_data_bean WHERE game_id = ?", [id])
            try db.run("DELETE FROM collect_game_table WHERE collect_game_id = ?", [id])
            try db.run("DELETE FROM recent_game WHERE recent_game_id = ?", [id])
        }
        for a in adding {
            let same = games.filter { $0.system == a.system }
            guard let first = same.first else { throw ArcadeError("The console has no system called \(a.system).") }
            // Use the emulator that most games of this system and file type use.
            let ext = (a.file as NSString).pathExtension.lowercased()
            let likeMe = same.filter { ($0.path as NSString).pathExtension.lowercased() == ext }
            let runner = Dictionary(grouping: likeMe.isEmpty ? same : likeMe, by: \.runner).max { $0.value.count < $1.value.count }!.key
            let search = a.name.lowercased()
            try db.run("""
                INSERT INTO game_data_bean (game_details_path, game_details_icon_path, game_play_time, game_scanline_value,
                game_name, image, video_id, timer, zh_CN, en_US, zh_TW, xml_path, ko_KR, game_type_id, game_is_mall,
                game_is_collected, game_type_name, game_name_pin_yin) VALUES (?,?,0,1,?,?,0,?,?,?,?,?,?,?,0,0,?,?)
                """, [a.path, "/storage/sdcard1/roms/\(a.system)/images/\(a.base).png", search, "./images/\(a.base).png",
                      runner, a.name, a.name, a.name, "./\(a.file)", a.name, first.typeID, a.system, search])
        }
        try db.run("COMMIT")
        guard try db.rows("PRAGMA quick_check").first?.first == "ok" else { throw ArcadeError("The edited catalogue failed its check. Nothing was sent to the console.") }
    }
}
