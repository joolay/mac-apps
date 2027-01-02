import SwiftUI

/// Scraped pictures are kept apart from a game's own picture, which is never replaced.
/// <library>/Scraped/<system>/<game>/ holds the choices; art-choice.json remembers what you picked.
enum ArtChoices {
    static func key(_ system: String, _ path: String) -> String {
        "\(system)/\(((path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased())"
    }

    static func folder(_ library: URL, _ key: String) -> URL { library.appendingPathComponent("Scraped/\(key)") }

    /// Best match first: the number at the front of each file name is its rank.
    static func candidates(_ library: URL, _ key: String) -> [URL] {
        let found = (try? FileManager.default.contentsOfDirectory(at: folder(library, key), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return found.filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func label(_ file: URL) -> String { String(file.deletingPathExtension().lastPathComponent.drop { $0 != " " }.dropFirst()) }

    static func picks(_ library: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: library.appendingPathComponent("art-choice.json")) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    static func picked(_ library: URL, _ key: String) -> URL? {
        guard let name = picks(library)[key] else { return nil }
        let file = folder(library, key).appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// Nil goes back to the game's own picture.
    static func pick(_ library: URL, _ key: String, _ file: URL?) throws {
        var all = picks(library)
        all[key] = file?.lastPathComponent
        try JSONEncoder().encode(all).write(to: library.appendingPathComponent("art-choice.json"), options: .atomic)
    }

    /// The games that have scraped pictures.
    static func scraped(_ library: URL) -> Set<String> {
        let root = library.appendingPathComponent("Scraped")
        var out: Set<String> = []
        for system in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] {
            for game in (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(system).path)) ?? [] {
                out.insert("\(system)/\(game)")
            }
        }
        return out
    }
}

/// The row of pictures in a game's details: its own one and everything scraped.
struct ArtPicker: View {
    @ObservedObject var model: Model
    let game: Game
    let mine: Bool

    var body: some View {
        let key = model.artKey(game)
        let choices = ArtChoices.candidates(model.library, key)
        let picked = ArtChoices.picks(model.library)[key]
        VStack(spacing: 6) {
            if !choices.isEmpty {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 8) {
                        tile("Original", model.originalArt(game), selected: picked == nil) { model.pickArt(game, nil) }
                        ForEach(choices, id: \.self) { file in
                            tile(ArtChoices.label(file), file, selected: picked == file.lastPathComponent) { model.pickArt(game, file) }
                        }
                    }
                    .padding(4)
                }
                .frame(height: 118)
            }
            Button(choices.isEmpty ? "Get artwork choices" : "Get more choices") { model.scrape([game], mine: mine, boxes: 6, screens: true) }
                .disabled(model.busy)
        }
    }

    private func tile(_ title: String, _ file: URL?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Group {
                    if let file, let image = Artwork.load(file, size: 180) { Image(nsImage: image).resizable().scaledToFit() }
                    else { Image(systemName: "photo").foregroundStyle(.tertiary) }
                }
                .frame(width: 90, height: 82)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(selected ? Color.accentColor : .clear, lineWidth: 3))
                Text(title).font(.caption2).lineLimit(1).frame(width: 90)
            }
        }
        .buttonStyle(.plain)
        .help(title)
    }
}
