import Foundation

/// Run by the build: edits a made-up catalogue and card, and fails the build if the result is wrong.
enum SelfTest {
    static func run() -> Never {
        do {
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("ja-test-\(UUID().uuidString)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let db = dir.appendingPathComponent("gameconsole.db")
            do {
                let d = try Database(db, create: true)
                try d.run("CREATE TABLE game_data_bean (game_id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, game_details_path TEXT, game_details_icon_path TEXT, game_play_time INTEGER NOT NULL, game_scanline_value INTEGER NOT NULL DEFAULT 0, game_recommend_type TEXT, game_name TEXT, base_tf_card_path TEXT, game_net_path TEXT, game_icon_net_path TEXT, image TEXT, video_id INTEGER NOT NULL, timer TEXT, zh_CN TEXT, en_US TEXT, zh_TW TEXT, xml_path TEXT, ko_KR TEXT, game_type_id INTEGER NOT NULL, game_is_mall INTEGER NOT NULL DEFAULT false, game_is_collected INTEGER NOT NULL DEFAULT false, game_type_name TEXT, game_name_tag TEXT, game_name_pin_yin TEXT)")
                try d.run("CREATE TABLE collect_game_table (collect_game_id INTEGER)")
                try d.run("CREATE TABLE recent_game (recent_game_id INTEGER)")
                for (name, runner) in [("a.nes", "nes"), ("b.zip", "nesh"), ("c.zip", "nesh")] {
                    try d.run("INSERT INTO game_data_bean (game_details_path, game_play_time, video_id, timer, en_US, game_type_id, game_type_name) VALUES (?,0,0,?,?,11,'nes')", ["roms/nes/\(name)", runner, name])
                }
            }
            let rom = dir.appendingPathComponent("It's new.zip")
            try Data("x".utf8).write(to: rom)
            let before = try Catalog.load(db)
            try Catalog.apply(to: db, removing: [before[0].id], adding: [Addition(source: rom, system: "nes", name: "It's new")])
            let after = try Catalog.load(db)
            precondition(after.count == 3, "wrong number of games")
            precondition(!after.contains { $0.id == before[0].id }, "game not removed")
            precondition(after.first { $0.name == "It's new" }?.runner == "nesh", "wrong emulator")
            let card = CardStore(root: dir.appendingPathComponent("card"))
            try card.put(rom, to: "roms/nes/It's new.zip")
            try card.put(rom, to: "roms/nes/It's new.zip")
            precondition(card.exists("roms/nes/It's new.zip"), "file not copied")
            precondition(AdbStore.quote("It's") == "'It'\\''s'", "bad quoting")
            print("SELFTEST OK")
            exit(0)
        } catch {
            print("error: self-test: \(error)")
            exit(1)
        }
    }
}
