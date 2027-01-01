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

            // Undo: back up the card, damage it, then put it back.
            let root = card.root
            try card.put(db, to: "gameconsole.db")
            let snapshot = dir.appendingPathComponent("snapshot")
            try Vault.backUpCard(root, to: snapshot, progress: { _, _ in }, stop: { false })
            try card.delete("roms/nes/It's new.zip")
            try Data("y".utf8).write(to: root.appendingPathComponent("gameconsole.db"))
            let restored = try Vault.putBack(snapshot, to: root, progress: { _, _ in })
            precondition(restored == 2, "put back \(restored) files, expected 2")
            precondition(fm.contentsEqual(atPath: db.path, andPath: root.appendingPathComponent("gameconsole.db").path), "catalogue not restored")
            let listed = try Catalog.load(db).filter { $0.name == "It's new" }
            let lib = dir.appendingPathComponent("library")
            let copied = try Vault.copyToLibrary(listed, from: card, console: "a", into: lib, progress: { _, _ in }, stop: { false })
            precondition(copied.copied == 1 && copied.missing == 0, "library copy failed")
            try card.delete("roms/nes/It's new.zip")
            let returned = try Vault.replaceMissing(listed, on: card, console: "a", library: lib, folders: [])
            precondition(returned == 1, "file not returned from library")
            precondition(card.exists("roms/nes/It's new.zip"), "file still missing")

            // A second console: same contents under another name, and other contents under the same name.
            let other = CardStore(root: dir.appendingPathComponent("card2"))
            let one = listed[0]
            let twin = Game(id: 90, system: "nes", name: "t", chinese: "", path: "roms/nes/renamed.zip", typeID: 11, runner: "nes")
            let x = dir.appendingPathComponent("x"), y = dir.appendingPathComponent("y")
            try Data("x".utf8).write(to: x)
            try Data("different".utf8).write(to: y)
            try other.put(x, to: twin.path)
            try other.put(y, to: one.path)
            let second = try Vault.copyToLibrary([twin, one], from: other, console: "b", into: lib, progress: { _, _ in }, stop: { false })
            precondition(second.duplicates == 1 && second.renamed == 1 && second.copied == 1, "duplicates: \(second)")
            precondition(fm.contentsEqual(atPath: lib.appendingPathComponent(one.path).path, andPath: x.path), "first game was overwritten")
            let known = Vault.index(lib)
            precondition(known[Vault.key("b", one.path)] == "roms/nes/It's new (2).zip", "wrong mapping")
            precondition(known[Vault.key("b", twin.path)] == one.path, "duplicate not linked")
            let again = try Vault.copyToLibrary([twin, one], from: other, console: "b", into: lib, progress: { _, _ in }, stop: { false })
            precondition(again.already == 2 && again.copied == 0, "copied twice: \(again)")

            // Scraper matching and list reading.
            let names = Scraper.group(["10-Yard Fight (Japan)", "10-Yard Fight (USA, Europe)"])
            precondition(Scraper.best(["10-Yard_Fight(J)"], in: names) == "10-Yard Fight (Japan)", "region match")
            precondition(Scraper.best(["10-Yard Fight"], in: names) == "10-Yard Fight (USA, Europe)", "default region")
            precondition(Scraper.best(["Other"], in: names) == nil, "false match")
            let dat = "game (\n\tcomment \"A (USA)\"\n\treleaseyear \"1991\"\n\trom ( crc 1 )\n)"
            precondition(Scraper.parseDat(dat, field: "releaseyear") == ["A (USA)": "1991"], "dat")
            precondition(Scraper.parseListing("<a href=\"A%20%28USA%29.png\">A</a>") == ["A (USA)"], "listing")
            print("SELFTEST OK")
            exit(0)
        } catch {
            print("error: self-test: \(error)")
            exit(1)
        }
    }
}
