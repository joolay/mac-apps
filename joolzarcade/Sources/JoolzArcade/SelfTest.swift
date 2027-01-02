import AppKit
import Foundation

/// Run by the build: edits a made-up catalogue and card, and fails the build if the result is wrong.
enum SelfTest {
    static func schema(_ d: Database) throws {
        try d.run("CREATE TABLE game_data_bean (game_id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, game_details_path TEXT, game_details_icon_path TEXT, game_play_time INTEGER NOT NULL, game_scanline_value INTEGER NOT NULL DEFAULT 0, game_recommend_type TEXT, game_name TEXT, base_tf_card_path TEXT, game_net_path TEXT, game_icon_net_path TEXT, image TEXT, video_id INTEGER NOT NULL, timer TEXT, zh_CN TEXT, en_US TEXT, zh_TW TEXT, xml_path TEXT, ko_KR TEXT, game_type_id INTEGER NOT NULL, game_is_mall INTEGER NOT NULL DEFAULT false, game_is_collected INTEGER NOT NULL DEFAULT false, game_type_name TEXT, game_name_tag TEXT, game_name_pin_yin TEXT)")
        try d.run("CREATE TABLE collect_game_table (collect_game_id INTEGER)")
        try d.run("CREATE TABLE recent_game (recent_game_id INTEGER)")
    }

    /// A made-up card with artwork, for opening the Games screen during the build.
    static func demoCard() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ja-demo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = try Database(dir.appendingPathComponent("gameconsole.db"), create: true)
        try schema(db)
        let systems = [("nes", 11), ("snes", 17), ("gba", 7)]
        let titles = ["Star Kart Racing", "Puzzle Garden", "Super Soccer", "Dragon Fighter", "Sky Quest"]
        for i in 0..<60 {
            let (system, type) = systems[i % 3]
            let images = dir.appendingPathComponent("roms/\(system)/images")
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
            try db.run("INSERT INTO game_data_bean (game_details_path, game_play_time, video_id, timer, en_US, zh_CN, game_type_id, game_type_name) VALUES (?,0,0,?,?,'',?,?)",
                       ["roms/\(system)/g\(i).bin", system, "\(titles[i % 5]) \(i / 5 + 1)", type, system])
            if i % 4 != 3 { try picture(hue: Double(i) / 60).write(to: images.appendingPathComponent("g\(i).png")) }
        }
        return dir
    }

    private static func picture(hue: Double) -> Data {
        let image = NSImage(size: NSSize(width: 160, height: 120), flipped: false) { rect in
            NSColor(hue: hue, saturation: 0.7, brightness: 0.8, alpha: 1).setFill(); rect.fill()
            NSColor.white.withAlphaComponent(0.8).setFill(); NSBezierPath(ovalIn: rect.insetBy(dx: 50, dy: 30)).fill()
            return true
        }
        return NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
    }

    /// Talks to the companion's server running on the build machine: port, pairing code, folder it serves.
    static func wifi(_ args: [String]) -> Never {
        do {
            let fm = FileManager.default
            let root = URL(fileURLWithPath: args[2]), dir = fm.temporaryDirectory.appendingPathComponent("ja-wifi-\(UUID().uuidString)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let s = WifiStore(host: "127.0.0.1", port: UInt16(args[0])!, token: args[1])
            let info = try s.info()
            precondition(info.version == "test" && info.writable, "info wrong")
            let data = Data((0..<3_000_000).map { UInt8($0 % 251) })
            let source = dir.appendingPathComponent("source"), back = dir.appendingPathComponent("back")
            try data.write(to: source)
            let rel = "roms/nes/Wi-Fi test (中文) & more.nes"
            let before = try s.exists(rel)
            precondition(!before, "should not exist")
            try s.put(source, to: rel)
            try s.put(source, to: rel)
            let saved = try s.exists(rel)
            precondition(saved, "not saved")
            precondition(fm.contents(atPath: root.appendingPathComponent(rel).path) == data, "saved wrongly")
            try s.get(rel, to: back)
            precondition(fm.contents(atPath: back.path) == data, "read wrongly")
            try s.delete(rel)
            let left = try s.exists(rel)
            precondition(!left, "not removed")
            precondition((try? s.put(source, to: "../outside")) == nil, "escaped the card")
            precondition((try? WifiStore(host: s.host, port: s.port, token: String(repeating: "0", count: 32)).exists("x")) == nil, "wrong code accepted")
            print("WIFITEST OK")
            exit(0)
        } catch {
            print("error: wifi test: \(error.localizedDescription)")
            exit(1)
        }
    }

    /// Sets the firmware tool up for real and checks the backup and restore bookkeeping. No console needed.
    static func firmware() -> Never {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                try await Firmware.setUp(say: { print($0) })
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ja fw \(UUID().uuidString)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                _ = try Firmware.run(["rf", "--help"], in: folder, progress: { _ in }, say: { _ in }, stop: { false })
                let full = folder.appendingPathComponent("flash.bin")
                var image = Data(count: 4096)
                try image.write(to: full)
                if (try? Firmware.check(folder, log: "with flash size 0x1000")) != nil { throw ArcadeError("an empty copy passed") }
                image.replaceSubrange(2048..<2056, with: Data("ANDROID!".utf8))
                try image.write(to: full)
                if (try? Firmware.check(folder, log: "with flash size 0x2000")) != nil { throw ArcadeError("a short backup passed") }
                try Firmware.check(folder, log: "Dumping sector 0/addr 0x0 with flash size 0x1000 as flash.bin.")
                if try Firmware.restoreArguments(folder) != ["wf", "flash.bin"] { throw ArcadeError("wrong restore command") }
                try Data(count: 4096).write(to: full)
                if (try? Firmware.restoreArguments(folder)) != nil { throw ArcadeError("a changed backup would be restored") }

                let lib = folder.appendingPathComponent("library")
                for name in ["Card backups/a", "Card backups/b.unfinished", "Console backups/c.unfinished", "Firmware backups/d", "Firmware backups/e"] {
                    try FileManager.default.createDirectory(at: lib.appendingPathComponent(name), withIntermediateDirectories: true)
                }
                try Data().write(to: lib.appendingPathComponent("Firmware backups/e/complete.json"))
                let failed = Vault.failedBackups(in: lib).map(\.lastPathComponent).sorted()
                if failed != ["b.unfinished", "c.unfinished", "d"] { throw ArcadeError("failed backups: \(failed)") }
                try FileManager.default.createDirectory(at: lib.appendingPathComponent("Card backups/z"), withIntermediateDirectories: true)
                let extra = Vault.extraBackups(in: lib).map(\.lastPathComponent)
                if extra != ["z"] { throw ArcadeError("the original would not be the one kept: \(extra)") }
                try FileManager.default.createDirectory(at: lib.appendingPathComponent("Card backups/zz [Y3506]"), withIntermediateDirectories: true)
                if Vault.extraBackups(in: lib).map(\.lastPathComponent) != ["z"] { throw ArcadeError("another device's original would be removed") }
                if Firmware.percent("Progress: |##| 12.5% Read 45.0% x") != 0.45 { throw ArcadeError("progress") }
                print("FIRMWARE OK"); exit(0)
            } catch { print("error: \(error.localizedDescription)"); exit(1) }
        }
        done.wait(); exit(1)
    }

    static func run() -> Never {
        do {
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("ja-test-\(UUID().uuidString)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let db = dir.appendingPathComponent("gameconsole.db")
            do {
                let d = try Database(db, create: true)
                try schema(d)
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

            // A read-only ("locked") file on a card must back up, copy to the library, restore and delete.
            let locked = CardStore(root: dir.appendingPathComponent("card3"))
            try locked.put(rom, to: "roms/nes/locked.nes")
            let lockedFile = locked.root.appendingPathComponent("roms/nes/locked.nes")
            try fm.setAttributes([.immutable: true], ofItemAtPath: lockedFile.path)
            let naive = dir.appendingPathComponent("naive.part")
            try fm.copyItem(at: lockedFile, to: naive)
            do { try fm.moveItem(at: naive, to: dir.appendingPathComponent("naive")); print("::notice::Plain copy of a locked file renamed without error") }
            catch { print("::notice::Plain copy of a locked file fails: \(error.localizedDescription)") }
            Files.unlock(naive)
            let lockedBackup = dir.appendingPathComponent("locked backup")
            try Vault.backUpCard(locked.root, to: lockedBackup, progress: { _, _ in }, stop: { false })
            let lockedGame = Game(id: 91, system: "nes", name: "l", chinese: "", path: "roms/nes/locked.nes", typeID: 11, runner: "nes")
            let lockedResult = try Vault.copyToLibrary([lockedGame], from: locked, console: "c", into: lib, progress: { _, _ in }, stop: { false })
            precondition(lockedResult.copied + lockedResult.duplicates == 1, "locked file not copied")
            try locked.delete("roms/nes/locked.nes")
            let back = try Vault.putBack(lockedBackup, to: locked.root, progress: { _, _ in })
            precondition(back == 1, "locked file not put back")
            // Support files: a replaced or removed file is kept first.
            let sc = dir.appendingPathComponent("support card"), keep = dir.appendingPathComponent("keep")
            try fm.createDirectory(at: sc.appendingPathComponent("System/sub"), withIntermediateDirectories: true)
            try Data("old".utf8).write(to: sc.appendingPathComponent("System/bios.bin"))
            try Data("x".utf8).write(to: sc.appendingPathComponent("System/sub/.hidden"))
            let newer = dir.appendingPathComponent("bios.bin")
            try Data("new".utf8).write(to: newer)
            try Support.add([newer], to: "System", card: sc, keep: keep)
            precondition(Support.list(sc, "").map(\.name) == ["System"], "top level wrong")
            precondition(Support.list(sc, "System").map(\.name) == ["sub", "bios.bin"], "folder list wrong")
            precondition(fm.contents(atPath: sc.appendingPathComponent("System/bios.bin").path) == Data("new".utf8), "not replaced")
            precondition(fm.contents(atPath: keep.appendingPathComponent("System/bios.bin").path) == Data("old".utf8), "old not kept")
            try Support.remove("System/sub", card: sc, keep: keep)
            precondition(!fm.fileExists(atPath: sc.appendingPathComponent("System/sub").path), "not removed")
            precondition(fm.fileExists(atPath: keep.appendingPathComponent("System/sub/.hidden").path), "hidden file lost")
            precondition(Model.wifiIP("lo UP 127.0.0.1/8 0x49 00:00\nwlan0    UP    192.168.31.219/24  0x00001043 aa:bb") == "192.168.31.219", "netcfg not read")
            precondition(Model.wifiIP("wlan0 DOWN 0.0.0.0/0 0x1002 aa:bb") == nil, "down Wi-Fi accepted")
            // A finished card backup goes into the library once, sharing identical files.
            let old = dir.appendingPathComponent("old backup"), imported = dir.appendingPathComponent("imported library")
            try fm.createDirectory(at: old.appendingPathComponent("roms/nes"), withIntermediateDirectories: true)
            let bdb = try Database(old.appendingPathComponent("gameconsole.db"), create: true)
            try schema(bdb)
            for name in ["a", "b"] {
                try Data("same".utf8).write(to: old.appendingPathComponent("roms/nes/\(name).nes"))
                try bdb.run("INSERT INTO game_data_bean (game_details_path, game_play_time, video_id, timer, en_US, zh_CN, game_type_id, game_type_name) VALUES (?,0,0,'nes','n','x',11,'nes')", ["roms/nes/\(name).nes"])
            }
            let first = try Vault.importBackups([old], console: "c", into: imported, progress: { _, _ in }, stop: { false })
            precondition(first.copied == 1 && first.duplicates == 1, "backup import wrong")
            let repeated = try Vault.importBackups([old], console: "c", into: imported, progress: { _, _ in }, stop: { false })
            precondition(repeated.copied == 0 && repeated.already == 0, "backup imported twice")
            // Other layouts: folder-per-system cards and the game stick's list.
            let er = dir.appendingPathComponent("EASYROMS test")
            for f in ["nes", "psx", "genesis", "bios"] { try fm.createDirectory(at: er.appendingPathComponent(f), withIntermediateDirectories: true) }
            for f in ["nes/a.zip", "psx/Disc.cue", "psx/Disc (Track 1).bin", "genesis/b.md", "genesis/notes.txt"] {
                try Data(f.utf8).write(to: er.appendingPathComponent(f))
            }
            try Data("<gameList><game><path>./a.zip</path><name>Nice Name</name></game></gameList>".utf8).write(to: er.appendingPathComponent("nes/gamelist.xml"))
            precondition(Layout.detect(er) == .easyroms, "folders card not recognised")
            let found = try Cards.load(CardStore(root: er), .easyroms).0
            precondition(found.map(\.path).sorted() == ["genesis/b.md", "nes/a.zip", "psx/Disc.cue"], "folder games: \(found.map(\.path))")
            precondition(found.first { $0.system == "nes" }?.name == "Nice Name", "gamelist name not used")
            precondition(found.first { $0.system == "megadrive" }?.shelfPath == "roms/megadrive/b.md", "library folder wrong")
            precondition(Cards.companions("psx/Disc.cue", root: er) == ["psx/Disc (Track 1).bin"], "disc track missed")
            let shelf = dir.appendingPathComponent("shelf")
            _ = try Vault.copyToLibrary(found, from: CardStore(root: er), console: "y3506", into: shelf, progress: { _, _ in }, stop: { false })
            let mine = Cards.library(shelf, titles: Vault.titles(shelf))
            precondition(mine.count == 3 && mine.contains { $0.name == "Nice Name" }, "library list: \(mine.map(\.path))")

            let gs = dir.appendingPathComponent("stick card")
            try fm.createDirectory(at: gs.appendingPathComponent("game/fc"), withIntermediateDirectories: true)
            do {
                let d = try Database(gs.appendingPathComponent("game/games.db"), create: true)
                try d.run("CREATE TABLE tbl_game (gameid INTEGER, game CHAR, suffix CHAR, zh_id INTEGER, en_id INTEGER, timer CHAR)")
                try d.run("CREATE TABLE tbl_en (en_id INTEGER, en_title CHAR)")
                try d.run("CREATE TABLE tbl_zh (zh_id INTEGER, zh_title CHAR)")
                for i in 1...2 {
                    try d.run("INSERT INTO tbl_game VALUES (?,?,'.zip',?,?,'/sdcard/game/fc')", [i, "g\(i)", i, i])
                    try d.run("INSERT INTO tbl_en VALUES (?,?)", [i, "Game \(i)"])
                }
            }
            precondition(Layout.detect(gs) == .gamestick, "stick card not recognised")
            let sticks = try Cards.load(CardStore(root: gs), .gamestick).0
            precondition(sticks.map(\.path) == ["game/fc/g1.zip", "game/fc/g2.zip"] && sticks[0].system == "nes" && sticks[0].name == "Game 1", "stick list: \(sticks)")
            let edited = dir.appendingPathComponent("edited.db")
            try fm.copyItem(at: gs.appendingPathComponent("game/games.db"), to: edited)
            try Cards.removeFromStick(edited, ids: [1])
            let kept = try Cards.list(edited, .gamestick).map(\.name)
            precondition(kept == ["Game 2"], "stick removal")

            let settings = CardSettings(console: ConsoleProfile.builtIn[1], listView: true, removeFiles: true)
            try settings.write(er)
            precondition(CardSettings.read(er)?.console.id == "y3506" && CardSettings.read(er)?.listView == true, "card settings lost")
            func game(_ name: String, _ file: String? = nil) -> Game {
                Game(id: 1, system: "nes", name: name, chinese: "", path: "roms/nes/\(file ?? name).zip", typeID: 0, runner: "")
            }
            for n in ["Strip Fighter II (Japan)", "Custer's Revenge (USA)", "Beat 'Em & Eat 'Em (USA)", "AV Mahjong Club (Asia) (Unl)"] {
                precondition(Flags.kind(game(n), fine: []) == .adult, "not flagged adult: \(n)")
            }
            for n in ["Mortal Kombat II (USA)", "Doom (USA)", "NARC(U)"] { precondition(Flags.kind(game(n), fine: []) == .violent, "not flagged violent: \(n)") }
            for n in ["Indiana Jones and the Temple of Doom (USA)", "Booby.Kids(J)", "Spy vs Spy - Operation Boobytrap (U)", "Ernarc.No.Zaihou(J)", "Comic strip", "Lady Bug"] {
                precondition(Flags.kind(game(n), fine: []) == nil, "wrongly flagged: \(n)")
            }
            precondition(Flags.kind(game("Doom (USA)"), fine: ["doom (usa).zip"]) == nil, "cleared flag still shown")
            for n in ["Star.Luster(J)", "Sailor Moon (Japan)", "Bugs Bunny (U) (PT-BR)", "Aladdin [Chinese version]", "超级玛丽"] {
                precondition(Flags.nonEnglish(game(n)), "should be non-English: \(n)")
            }
            for n in ["Mortal Kombat (USA)", "Doom (Japan) (En)", "Contra (Japan, USA)", "Lady Bug", "Love Angel (American Version)"] {
                precondition(!Flags.nonEnglish(game(n)), "should be English: \(n)")
            }
            precondition(Flags.nonEnglish(game("Love Angel", "爱天使(日版)")), "Japanese release file missed")
            let releases = Scraper.group(["Contra (USA)", "Contra (Japan)", "Contra (Europe)", "Other (USA)"])
            precondition(Scraper.variants(["Contra (J)"], in: releases, limit: 2) == ["Contra (Japan)", "Contra (USA)"], "variants")
            let artLib = FileManager.default.temporaryDirectory.appendingPathComponent("ja-art-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: artLib) }
            let artKey = ArtChoices.key("nes", "roms/nes/Contra (USA).zip")
            try FileManager.default.createDirectory(at: ArtChoices.folder(artLib, artKey), withIntermediateDirectories: true)
            for n in ["8 Title screen.png", "1 Contra (USA).png"] { try Data("x".utf8).write(to: ArtChoices.folder(artLib, artKey).appendingPathComponent(n)) }
            let found = ArtChoices.candidates(artLib, artKey)
            precondition(found.map(ArtChoices.label) == ["Contra (USA)", "Title screen"], "candidate order")
            try ArtChoices.pick(artLib, artKey, found[1])
            precondition(ArtChoices.picked(artLib, artKey)?.lastPathComponent == "8 Title screen.png", "pick")
            try ArtChoices.pick(artLib, artKey, nil)
            precondition(ArtChoices.picked(artLib, artKey) == nil, "back to original")
            precondition(ArtChoices.scraped(artLib) == [artKey], "scraped list")
            print("SELFTEST OK")
            exit(0)
        } catch {
            print("error: self-test: \(error)")
            exit(1)
        }
    }
}
