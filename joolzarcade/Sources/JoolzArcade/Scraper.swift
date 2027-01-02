import Foundation
import ImageIO

struct Details: Codable, Equatable {
    var match = ""
    var year: String?
    var developer: String?
    var genre: String?
}

/// Finds box art and details in the free libretro collections (no account needed).
/// Only the system and game names are matched here on the Mac; nothing about the library is uploaded.
struct Scraper {
    static let systems: [String: String] = [
        "nes": "Nintendo - Nintendo Entertainment System", "snes": "Nintendo - Super Nintendo Entertainment System",
        "gb": "Nintendo - Game Boy", "gbc": "Nintendo - Game Boy Color", "gba": "Nintendo - Game Boy Advance",
        "megadrive": "Sega - Mega Drive - Genesis", "genesis": "Sega - Mega Drive - Genesis",
        "gamegear": "Sega - Game Gear", "sms": "Sega - Master System - Mark III", "atari2600": "Atari - 2600",
        "pcengine": "NEC - PC Engine - TurboGrafx 16", "ngpc": "SNK - Neo Geo Pocket Color",
        "psx": "Sony - PlayStation", "psp": "Sony - PlayStation Portable", "wonder": "Bandai - WonderSwan Color",
        "arcade": "MAME", "cps1": "MAME", "cps2": "MAME", "cps3": "MAME",
    ]

    /// The name without region or revision tags, punctuation and capitals.
    static func plain(_ name: String) -> String {
        name.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: "", options: .regularExpression)
            .lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// The best entry for a game: the exact name, otherwise the same title, preferring the same region.
    static func best(_ candidates: [String], in names: [String: [String]]) -> String? {
        for wanted in candidates {
            guard let found = names[plain(wanted)], !plain(wanted).isEmpty else { continue }
            if let exact = found.first(where: { $0.caseInsensitiveCompare(wanted) == .orderedSame }) { return exact }
            let japan = wanted.range(of: #"\((J|Japan)[^)]*\)"#, options: .regularExpression) != nil
            let preferred = japan ? ["(Japan"] : ["(USA", "(World", "(Europe"]
            for region in preferred { if let hit = found.sorted(by: { $0.count < $1.count }).first(where: { $0.contains(region) }) { return hit } }
            return found.min { $0.count < $1.count }
        }
        return nil
    }

    /// The best match, then the other releases of the same title.
    static func variants(_ candidates: [String], in names: [String: [String]], limit: Int) -> [String] {
        guard let first = best(candidates, in: names) else { return [] }
        let others = (names[plain(first)] ?? []).filter { $0 != first }.sorted { ($0.count, $0) < ($1.count, $1) }
        return Array(([first] + others).prefix(limit))
    }

    static func group(_ names: [String]) -> [String: [String]] { Dictionary(grouping: names, by: plain) }

    /// Reads one of libretro's .dat lists: game name to value.
    static func parseDat(_ text: String, field: String) -> [String: String] {
        var out: [String: String] = [:], name = ""
        for line in text.split(whereSeparator: \.isNewline) {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard let open = l.firstIndex(of: "\""), let close = l.lastIndex(of: "\""), open < close else { continue }
            let value = String(l[l.index(after: open)..<close])
            if l.hasPrefix("comment ") { name = value }
            else if l.hasPrefix(field + " "), !name.isEmpty { out[name] = value }
        }
        return out
    }

    static func parseListing(_ html: String) -> [String] {
        html.components(separatedBy: "href=\"").dropFirst().compactMap { part in
            guard let end = part.firstIndex(of: "\""), let file = String(part[..<end]).removingPercentEncoding,
                  file.hasSuffix(".png") else { return nil }
            return String(file.dropLast(4))
        }
    }

    // MARK: Downloading

    private static func encoded(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) ?? s
    }

    static func fetch(_ address: String) async throws -> Data? {
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url); request.timeoutInterval = 60
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard code == 200 else { throw ArcadeError("The libretro server answered \(code). Try again later.") }
        return data
    }

    struct Source {
        var art: [String: [String]] = [:]
        var names: [String: [String]] = [:]
        var year: [String: String] = [:], developer: [String: String] = [:], genre: [String: String] = [:]
    }

    static func source(for system: String) async throws -> Source? {
        guard let name = systems[system] else { return nil }
        var s = Source()
        if let listing = try await fetch("https://thumbnails.libretro.com/\(encoded(name))/Named_Boxarts/") {
            s.art = group(parseListing(String(decoding: listing, as: UTF8.self)))
        }
        let base = "https://raw.githubusercontent.com/libretro/libretro-database/master/metadat"
        func dat(_ field: String) async throws -> [String: String] {
            guard let data = try await fetch("\(base)/\(field)/\(encoded(name)).dat") else { return [:] }
            return parseDat(String(decoding: data, as: UTF8.self), field: field)
        }
        s.year = try await dat("releaseyear"); s.developer = try await dat("developer"); s.genre = try await dat("genre")
        s.names = group(Array(Set(s.year.keys).union(s.developer.keys).union(s.genre.keys)))
        return s
    }

    static func picture(_ system: String, _ match: String, kind: String = "Named_Boxarts") async throws -> Data? {
        guard let name = systems[system] else { return nil }
        return try await fetch("https://thumbnails.libretro.com/\(encoded(name))/\(kind)/\(encoded(match)).png")
    }

    /// Saves a picture as a PNG no bigger than the console needs.
    static func savePicture(_ data: Data, to url: URL) throws {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 480] as CFDictionary
        let temp = url.appendingPathExtension("part")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let out = CGImageDestinationCreateWithURL(temp as CFURL, "public.png" as CFString, 1, nil) else {
            throw ArcadeError("That picture couldn't be read.")
        }
        CGImageDestinationAddImage(out, image, nil)
        guard CGImageDestinationFinalize(out) else { throw ArcadeError("Couldn't save the picture.") }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: temp, to: url)
    }

    static func loadDetails(_ library: URL) -> [String: Details] {
        guard let data = try? Data(contentsOf: library.appendingPathComponent("details.json")) else { return [:] }
        return (try? JSONDecoder().decode([String: Details].self, from: data)) ?? [:]
    }

    struct Result { var pictures = 0, details = 0, notFound = 0, failed = 0 }

    /// Downloads pictures to choose from into Scraped, beside the game's own picture, which isn't touched.
    static func collect(_ games: [Game], console: String, library: URL, boxes: Int, screens: Bool,
                        progress: (Int, Int) -> Void, stop: () -> Bool) async throws -> Result {
        let fm = FileManager.default
        let folder = library.appendingPathComponent("Games")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var result = Result(), details = loadDetails(library)
        let known = Vault.index(folder)
        func save() { try? JSONEncoder().encode(details).write(to: library.appendingPathComponent("details.json"), options: .atomic) }
        defer { save() }
        var done = 0
        for (system, list) in Dictionary(grouping: games, by: \.system).sorted(by: { $0.key < $1.key }) {
            if stop() { break }
            guard let source = try await source(for: system) else { done += list.count; result.notFound += list.count; continue }
            for g in list {
                if stop() { break }
                done += 1
                defer { progress(done, games.count); if done % 100 == 0 { save() } }
                let stem = ((g.path as NSString).lastPathComponent as NSString).deletingPathExtension
                let wanted = [stem, g.name]
                let key = Vault.key(console, g.path)
                if details[key] == nil, let match = best(wanted, in: source.names) {
                    details[key] = Details(match: match, year: source.year[match], developer: source.developer[match], genre: source.genre[match])
                    result.details += 1
                }
                let matches = variants(wanted, in: source.art, limit: boxes)
                guard let first = matches.first else { result.notFound += 1; continue }
                let into = ArtChoices.folder(library, ArtChoices.key(g.system, Vault.libraryPath(g, console: console, in: folder, index: known) ?? g.path))
                var wantedFiles = matches.enumerated().map { (file: "\($0.offset + 1) \($0.element).png", kind: "Named_Boxarts", match: $0.element) }
                if screens {
                    wantedFiles += [(file: "8 Title screen.png", kind: "Named_Titles", match: first),
                                    (file: "9 Screenshot.png", kind: "Named_Snaps", match: first)]
                }
                for item in wantedFiles {
                    let to = into.appendingPathComponent(item.file)
                    if fm.fileExists(atPath: to.path) { continue }
                    do {
                        if let data = try await picture(system, item.match, kind: item.kind) { try savePicture(data, to: to); result.pictures += 1 }
                    } catch { result.failed += 1 }
                }
            }
        }
        return result
    }

    /// Fills in what is missing. Existing pictures and details are never replaced.
    static func run(_ games: [Game], console: String, library: URL, card: URL?, writeCard: Bool,
                    progress: (Int, Int) -> Void, stop: () -> Bool) async throws -> Result {
        let fm = FileManager.default
        let folder = library.appendingPathComponent("Games")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var result = Result(), details = loadDetails(library)
        let known = Vault.index(folder)
        func save() { try? JSONEncoder().encode(details).write(to: library.appendingPathComponent("details.json"), options: .atomic) }
        defer { save() }
        let grouped = Dictionary(grouping: games, by: \.system)
        var done = 0
        for (system, list) in grouped.sorted(by: { $0.key < $1.key }) {
            if stop() { break }
            guard let source = try await source(for: system) else { done += list.count; result.notFound += list.count; continue }
            for g in list {
                if stop() { break }
                done += 1
                defer { progress(done, games.count); if done % 100 == 0 { save() } }
                let key = Vault.key(console, g.path)
                let stem = ((g.path as NSString).lastPathComponent as NSString).deletingPathExtension
                let wanted = [stem, g.name]
                var found = false
                if details[key] == nil, let match = best(wanted, in: source.names) {
                    details[key] = Details(match: match, year: source.year[match], developer: source.developer[match], genre: source.genre[match])
                    result.details += 1
                    found = true
                }
                let own = Vault.libraryPath(g, console: console, in: folder, index: known) ?? g.path
                let local = folder.appendingPathComponent(Vault.artwork(system: g.system, path: own))
                let onCard = card.map { $0.appendingPathComponent(Vault.artwork(g)) }
                let cardHasIt = onCard.map { fm.fileExists(atPath: $0.path) } ?? false
                if !fm.fileExists(atPath: local.path) && !cardHasIt, let match = best(wanted, in: source.art) {
                    do {
                        if let data = try await picture(system, match) { try savePicture(data, to: local); result.pictures += 1; found = true }
                    } catch { result.failed += 1 }
                }
                if writeCard, let onCard, !cardHasIt, fm.fileExists(atPath: local.path) {
                    do {
                        try fm.createDirectory(at: onCard.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try Files.copy(local, onCard)
                    } catch { result.failed += 1 }
                }
                if !found && details[key] == nil && !cardHasIt && !fm.fileExists(atPath: local.path) { result.notFound += 1 }
            }
        }
        return result
    }
}
