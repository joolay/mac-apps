import AppKit
import Foundation

struct SyncOptions {
    var numberFiles = true      // "001 - Artist - Title.mp3" so players keep the playlist order
    var removeStale = true      // only inside the synced playlist folders: delete music files no longer in the playlist
    var writeM3U = true
    var preferMP3 = true
    var ejectWhenDone = false
    var downloadMissing = true  // songs not yet saved as music files on the Umbrel are saved first, then copied
    var bitrate = 320           // for those new saves: 128, 192, 256 or 320 (mp3)
}

@MainActor
final class Syncer: ObservableObject {
    @Published var running = false
    @Published var status = ""
    @Published var progress = 0.0
    @Published var log: [String] = []
    private var cancelled = false
    private var umbrelJobStarted = false
    private let audioExt: Set<String> = ["mp3", "m4a", "opus", "flac", "wav"]

    func cancel() { cancelled = true }
    private func say(_ s: String) { log.append(s) }

    /// FAT32 / exFAT cards can't hold  / \ : * ? " < > |  and dislike trailing dots or spaces.
    static func safe(_ s: String, limit: Int = 90) -> String {
        var out = String(s.map { "/\\:*?\"<>|".contains($0) || $0.isNewline ? "_" : $0 })
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespaces))
        if out.count > limit { out = String(out.prefix(limit)).trimmingCharacters(in: .whitespaces) }
        return out.isEmpty ? "Untitled" : out
    }

    private struct Item { let file: SavedFile; let name: String; let title: String; let secs: Int }
    private struct Plan { let items: [Item]; let missing: [Track] }

    private func pick(_ files: [SavedFile], preferMP3: Bool) -> SavedFile {
        if preferMP3, let mp3 = files.first(where: { $0.path.lowercased().hasSuffix(".mp3") }) { return mp3 }
        return files[0]
    }

    /// Matches a playlist's songs against the music files that exist on the Umbrel right now.
    private func plan(api: JamzAPI, playlist: Playlist, options: SyncOptions) async throws -> Plan {
        let tracks = try await api.tracks(of: playlist.id)
        var byTrack: [String: [SavedFile]] = [:]
        for f in try await api.savedFiles() { if let id = f.track_id, !id.isEmpty { byTrack[id, default: []].append(f) } }
        var items: [Item] = [], missing: [Track] = []
        var used = Set<String>()
        for (i, t) in tracks.enumerated() {
            guard let files = byTrack[t.id], !files.isEmpty else { missing.append(t); continue }
            let f = pick(files, preferMP3: options.preferMP3)
            let ext = (f.path as NSString).pathExtension.lowercased()
            let label = "\(t.artist ?? "Unknown") - \(t.title ?? "Untitled")"
            let prefix = options.numberFiles ? String(format: "%03d - ", i + 1) : ""
            let base = Self.safe(label, limit: 100)
            var name = prefix + base + "." + ext
            var n = 2
            while used.contains(name.lowercased()) { name = prefix + base + " (\(n))." + ext; n += 1 }
            used.insert(name.lowercased())
            items.append(Item(file: f, name: name, title: label, secs: (t.duration_ms ?? 0) / 1000))
        }
        return Plan(items: items, missing: missing)
    }

    /// Has the Umbrel save the playlist's missing songs and waits for it. Returns when its job is finished.
    private func saveOnUmbrel(api: JamzAPI, playlist: Playlist, missing: Int, options: SyncOptions) async throws {
        status = "Asking your Umbrel to save \(missing) song(s) of “\(playlist.name)”…"
        // The Umbrel runs one save at a time: if the web app is already saving something, wait our turn.
        while true {
            if cancelled { throw CancellationError() }
            do { try await api.startSave(playlist: playlist.id, format: "mp3", rate: options.bitrate); umbrelJobStarted = true; break }
            catch let e as APIError { if case .server(409, _) = e { try await Task.sleep(nanoseconds: 3_000_000_000); continue }; throw e }
        }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        while true {
            if cancelled { await api.cancelSave(); throw CancellationError() }
            let j = try await api.saveJob()
            status = "Umbrel is saving “\(playlist.name)”: \(j.done ?? 0) of \(j.total ?? 0) songs…"
            if !j.running {
                if (j.errors ?? 0) > 0 { say("The Umbrel could not save \(j.errors ?? 0) song(s) of “\(playlist.name)”" + ((j.message ?? "").isEmpty ? "." : ": \(j.message ?? "")")) }
                umbrelJobStarted = false
                return
            }
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    /// Free bytes on the card's volume, or nil when the system can't tell (then nothing is blocked: a full card shows up as a failed copy).
    static func freeSpace(_ url: URL) -> Int64? {
        if let a = try? FileManager.default.attributesOfFileSystem(forPath: url.path), let n = a[.systemFreeSize] as? NSNumber, n.int64Value > 0 { return n.int64Value }
        return nil
    }

    /// Copies a downloaded file into a card's playlist folder (via a .part file so a pulled card never keeps half a song).
    nonisolated static func place(_ tmp: URL, in folder: URL, as name: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(name), part = folder.appendingPathComponent(name + ".part")
        try? fm.removeItem(at: part)
        try fm.copyItem(at: tmp, to: part)
        try? fm.removeItem(at: target)
        try fm.moveItem(at: part, to: target)
    }

    private struct Target { let dest: URL; let folder: URL; var name: String { dest.lastPathComponent } }

    /// Syncs the playlists to every card at the same time: each song is fetched from the Umbrel once and written to all cards in parallel.
    func run(api: JamzAPI, playlists: [Playlist], dests: [URL], options: SyncOptions) async {
        guard !running else { return }
        running = true; cancelled = false; log = []; progress = 0
        defer { running = false }
        let fm = FileManager.default
        var copied = 0, failed = 0
        do {
            for (index, pl) in playlists.enumerated() {
                if cancelled { throw CancellationError() }
                status = "Reading “\(pl.name)”…"
                var plan = try await self.plan(api: api, playlist: pl, options: options)

                // Songs the Umbrel doesn't have as music files yet: have it save them, then carry on with this playlist.
                if options.downloadMissing, !plan.missing.isEmpty {
                    try await saveOnUmbrel(api: api, playlist: pl, missing: plan.missing.count, options: options)
                    plan = try await self.plan(api: api, playlist: pl, options: options)
                }

                // What each card still needs, and does it fit? A card that is really full is skipped; the others carry on.
                var targets = dests.map { Target(dest: $0, folder: $0.appendingPathComponent(Self.safe(pl.name), isDirectory: true)) }
                var needs: [(Item, [Target])] = []
                var bytes: [URL: Int64] = [:]
                for it in plan.items {
                    var t: [Target] = []
                    for tg in targets {
                        let have = (try? fm.attributesOfItem(atPath: tg.folder.appendingPathComponent(it.name).path))?[.size] as? Int
                        if let have, let want = it.file.size, have == want { continue }
                        t.append(tg); bytes[tg.dest, default: 0] += Int64(it.file.size ?? 0)
                    }
                    if !t.isEmpty { needs.append((it, t)) }
                }
                for tg in targets {
                    if let free = Self.freeSpace(tg.dest), (bytes[tg.dest] ?? 0) > free {
                        let need = ByteCountFormatter.string(fromByteCount: bytes[tg.dest] ?? 0, countStyle: .file), have = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
                        say("Card “\(tg.name)” skipped for “\(pl.name)”: \(need) needed, \(have) free.")
                        targets.removeAll { $0.dest == tg.dest }
                        needs = needs.map { ($0.0, $0.1.filter { $0.dest != tg.dest }) }.filter { !$0.1.isEmpty }
                    }
                }
                if targets.isEmpty { throw NSError(domain: "JoolzJamzSync", code: 1, userInfo: [NSLocalizedDescriptionKey: "No card has room for “\(pl.name)”."]) }
                for tg in targets { try fm.createDirectory(at: tg.folder, withIntermediateDirectories: true) }

                for (n, (it, tgs)) in needs.enumerated() {
                    if cancelled { throw CancellationError() }
                    status = "“\(pl.name)”: copying \(n + 1) of \(needs.count) to \(tgs.count > 1 ? "\(tgs.count) cards" : tgs[0].name): \(it.name)"
                    do {
                        let tmp = try await api.download(path: it.file.path)
                        defer { try? fm.removeItem(at: tmp) }
                        let name = it.name
                        let results = await withTaskGroup(of: (String, String?).self) { group -> [(String, String?)] in
                            for tg in tgs { group.addTask { do { try Self.place(tmp, in: tg.folder, as: name); return (tg.name, nil) } catch { return (tg.name, error.localizedDescription) } } }
                            var out: [(String, String?)] = []
                            for await r in group { out.append(r) }
                            return out
                        }
                        for (card, err) in results {
                            if let err { failed += 1; say("Could not copy “\(name)” to “\(card)”: \(err)") } else { copied += 1 }
                        }
                    } catch let e as APIError {
                        if case .signedOut = e { throw e }
                        failed += 1; say("Could not fetch “\(it.name)”: \(e.localizedDescription)")
                    } catch {
                        failed += 1; say("Could not fetch “\(it.name)”: \(error.localizedDescription)")
                    }
                    progress = (Double(index) + Double(n + 1) / Double(max(needs.count, 1))) / Double(playlists.count)
                }

                // Tidy every card's folder and write its .m3u8.
                for tg in targets {
                    if options.removeStale {
                        let keep = Set(plan.items.map { $0.name.lowercased() })
                        for f in (try? fm.contentsOfDirectory(atPath: tg.folder.path)) ?? [] {
                            let ext = (f as NSString).pathExtension.lowercased()
                            if audioExt.contains(ext), !keep.contains(f.lowercased()) {
                                try? fm.removeItem(at: tg.folder.appendingPathComponent(f))
                                say("Removed “\(f)” from “\(tg.name)” (no longer in “\(pl.name)”).")
                            }
                        }
                    }
                    if options.writeM3U {
                        var m = "#EXTM3U\n"
                        for it in plan.items { m += "#EXTINF:\(it.secs),\(it.title)\n\(it.name)\n" }
                        try? m.write(to: tg.folder.appendingPathComponent(Self.safe(pl.name) + ".m3u8"), atomically: true, encoding: .utf8)
                    }
                }
                var line = "“\(pl.name)”: \(plan.items.count) songs on \(targets.map(\.name).joined(separator: " and "))"
                if !plan.missing.isEmpty { line += "; \(plan.missing.count) still missing on the Umbrel" + (options.downloadMissing ? " (it couldn't save them)." : " (skipped; switch on “Save missing songs on the Umbrel first”).") }
                say(line)
                progress = Double(index + 1) / Double(playlists.count)
            }
            status = failed == 0 ? "Done. \(copied) song copies written." : "Done with \(failed) problem(s). See the list below."
            if options.ejectWhenDone {
                for d in dests {
                    guard let vol = try? d.resourceValues(forKeys: [.volumeURLKey]).volume else { continue }
                    do { try NSWorkspace.shared.unmountAndEjectDevice(at: vol); say("“\(d.lastPathComponent)” was ejected. You can remove it.") }
                    catch { say("Couldn't eject “\(d.lastPathComponent)”: \(error.localizedDescription)") }
                }
            }
        } catch is CancellationError {
            if umbrelJobStarted { await api.cancelSave(); umbrelJobStarted = false }
            status = "Stopped. Songs already copied stay on the cards."
        } catch {
            status = error.localizedDescription
            say(error.localizedDescription)
        }
    }
}
