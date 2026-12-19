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

    func run(api: JamzAPI, playlists: [Playlist], dest: URL, options: SyncOptions) async {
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

                // What really needs copying, and does it fit?
                let folder = dest.appendingPathComponent(Self.safe(pl.name), isDirectory: true)
                var toCopy: [Item] = [], bytes = 0
                for it in plan.items {
                    let have = (try? fm.attributesOfItem(atPath: folder.appendingPathComponent(it.name).path))?[.size] as? Int
                    if let have, let want = it.file.size, have == want { continue }
                    toCopy.append(it); bytes += it.file.size ?? 0
                }
                if let free = try? dest.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, Int64(bytes) > free {
                    let need = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                    let have = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
                    throw NSError(domain: "JoolzJamzSync", code: 1, userInfo: [NSLocalizedDescriptionKey: "Not enough room on the card for “\(pl.name)”: \(need) needed, \(have) free."])
                }

                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                for (n, it) in toCopy.enumerated() {
                    if cancelled { throw CancellationError() }
                    status = "“\(pl.name)”: copying \(n + 1) of \(toCopy.count): \(it.name)"
                    do {
                        let tmp = try await api.download(path: it.file.path)
                        let target = folder.appendingPathComponent(it.name)
                        let part = folder.appendingPathComponent(it.name + ".part")
                        try? fm.removeItem(at: part)
                        try fm.moveItem(at: tmp, to: part)
                        try? fm.removeItem(at: target)
                        try fm.moveItem(at: part, to: target)
                        copied += 1
                    } catch let e as APIError {
                        if case .signedOut = e { throw e }
                        failed += 1; say("Could not copy “\(it.name)”: \(e.localizedDescription)")
                    } catch {
                        failed += 1; say("Could not copy “\(it.name)”: \(error.localizedDescription)")
                    }
                    progress = (Double(index) + Double(n + 1) / Double(max(toCopy.count, 1))) / Double(playlists.count)
                }

                // Tidy the folder and write its .m3u8.
                if options.removeStale {
                    let keep = Set(plan.items.map { $0.name.lowercased() })
                    for f in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
                        let ext = (f as NSString).pathExtension.lowercased()
                        if audioExt.contains(ext), !keep.contains(f.lowercased()) {
                            try? fm.removeItem(at: folder.appendingPathComponent(f))
                            say("Removed “\(f)” (no longer in “\(pl.name)”).")
                        }
                    }
                }
                if options.writeM3U {
                    var m = "#EXTM3U\n"
                    for it in plan.items { m += "#EXTINF:\(it.secs),\(it.title)\n\(it.name)\n" }
                    try m.write(to: folder.appendingPathComponent(Self.safe(pl.name) + ".m3u8"), atomically: true, encoding: .utf8)
                }
                var line = "“\(pl.name)”: \(plan.items.count) songs on the card"
                if !plan.missing.isEmpty { line += "; \(plan.missing.count) still missing on the Umbrel" + (options.downloadMissing ? " (it couldn't save them)." : " (skipped; switch on “Save missing songs on the Umbrel first”).") }
                say(line)
                progress = Double(index + 1) / Double(playlists.count)
            }
            status = failed == 0 ? "Done. \(copied) songs copied." : "Done with \(failed) problem(s). See the list below."
            if options.ejectWhenDone, let vol = try? dest.resourceValues(forKeys: [.volumeURLKey]).volume {
                do { try NSWorkspace.shared.unmountAndEjectDevice(at: vol); say("The card was ejected. You can remove it.") }
                catch { say("Couldn't eject the card: \(error.localizedDescription)") }
            }
        } catch is CancellationError {
            if umbrelJobStarted { await api.cancelSave(); umbrelJobStarted = false }
            status = "Stopped. Songs already copied stay on the card."
        } catch {
            status = error.localizedDescription
            say(error.localizedDescription)
        }
    }
}
