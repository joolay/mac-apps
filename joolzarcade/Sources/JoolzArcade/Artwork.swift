import SwiftUI
import ImageIO

/// Loads box art from the library or the card, and from the console for the large preview.
enum Artwork {
    private static let cache = NSCache<NSString, NSImage>()

    static func clear() { cache.removeAllObjects() }
    private static let lock = NSLock()
    private static var indexCache: (stamp: String, index: [String: String]) = ("", [:])

    static func index(_ library: URL) -> [String: String] {
        let file = library.appendingPathComponent("library.json")
        let date = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? .distantPast
        let stamp = "\(file.path) \(date.timeIntervalSince1970)"
        lock.lock(); defer { lock.unlock() }
        if indexCache.stamp != stamp { indexCache = (stamp, Vault.index(library)) }
        return indexCache.index
    }

    /// Reads a picture scaled down, so a long list stays quick.
    static func load(_ url: URL, size: Int) -> NSImage? {
        let key = "\(size) \(url.path)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size,
                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let image = NSImage(cgImage: picture, size: .zero)
        cache.setObject(image, forKey: key)
        return image
    }

    static func find(_ game: Game, console: String, library: URL, store: Store?, size: Int, fetch: Bool) async -> NSImage? {
        await Task.detached(priority: .utility) { () -> NSImage? in
            let rel = Vault.artwork(game)
            let own = index(library)[Vault.key(console, game.path)].map { Vault.artwork(system: game.system, path: $0) }
            // Your pick wins; scraped pictures otherwise only stand in when the game has none of its own.
            let root = library.deletingLastPathComponent()
            let key = ArtChoices.key(game.system, index(library)[Vault.key(console, game.path)] ?? game.path)
            if let pick = ArtChoices.picked(root, key), let image = load(pick, size: size) { return image }
            func scraped() -> NSImage? { ArtChoices.candidates(root, key).first.flatMap { load($0, size: size) } }
            if let own, let image = load(library.appendingPathComponent(own), size: size) { return image }
            // Pictures the scraper saved for games that aren't copied into the library yet.
            if let card = store as? CardStore, let image = load(card.root.appendingPathComponent(rel), size: size) { return image }
            if let image = load(library.appendingPathComponent(rel), size: size) { return image }
            if store is CardStore { return scraped() }
            guard fetch, let store else { return scraped() }
            let local = FileManager.default.temporaryDirectory.appendingPathComponent("ja-art-\(game.system)-\((rel as NSString).lastPathComponent)")
            if let image = load(local, size: size) { return image }
            guard (try? store.get(rel, to: local)) != nil else { return scraped() }
            return load(local, size: size)
        }.value
    }
}

struct Thumbnail: View {
    // Passed in, not taken from the environment: table cells on macOS don't receive environment objects.
    let model: Model
    let refresh: String
    let game: Game
    let size: CGFloat
    var fetch = false
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "photo").foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .task(id: "\(game.id) \(game.path) \(refresh)") {
            image = nil
            image = await model.artwork(game, size: Int(size * 2), fetch: fetch)
        }
    }
}

struct PreviewPanel: View {
    @EnvironmentObject var model: Model
    let game: Game?

    var body: some View {
        VStack(spacing: 10) {
            if let game {
                Thumbnail(model: model, refresh: model.artStamp, game: game, size: 240, fetch: true)
                Text(game.name).font(.headline).multilineTextAlignment(.center)
                                Text(game.system)
                if let d = model.details[Vault.key(model.consoleKey, game.path)] {
                    VStack(spacing: 2) {
                        Text([d.year, d.developer, d.genre].compactMap { $0 }.joined(separator: " · "))
                        Text("Matched as \(d.match)").font(.caption).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                }
                Text((game.path as NSString).lastPathComponent).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            } else {
                Text("Select a game to see its artwork.").foregroundStyle(.secondary)
            }
            Spacer()
        }
        .frame(width: 250)
    }
}
