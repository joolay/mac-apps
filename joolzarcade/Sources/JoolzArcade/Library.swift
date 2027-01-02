import SwiftUI

/// One category of games, shown as a row of covers.
struct Shelf: Identifiable, Sendable {
    let title: String
    let games: [Game]      // A to Z, for "See all"
    let featured: [Game]   // the ones shown in the row: games with pictures first, mixed up
    var id: String { title }
}

enum Shelves {
    static let names = ["nes": "Nintendo (NES)", "snes": "Super Nintendo", "gb": "Game Boy", "gbc": "Game Boy Color",
                        "gba": "Game Boy Advance", "megadrive": "Mega Drive", "sms": "Master System", "SMS": "Master System",
                        "gamegear": "Game Gear", "psx": "PlayStation", "psp": "PSP", "arcade": "Arcade", "cps1": "Capcom CPS-1",
                        "cps2": "Capcom CPS-2", "cps3": "Capcom CPS-3", "atari2600": "Atari 2600", "pcengine": "PC Engine",
                        "ngpc": "Neo Geo Pocket", "wonder": "WonderSwan"]

    static func name(_ system: String) -> String { names[system] ?? system.capitalized }

    /// Categories worked out from the title, so they are there before any details are looked up.
    static let themes: [(String, [String])] = [
        ("Mario and friends", ["mario", "yoshi", "wario", "donkey kong", "luigi"]),
        ("Fighting", ["fighter", "fighting", "kombat", "boxing", "wrestl", "street fight"]),
        ("Racing", ["racing", "racer", "race", "kart", "rally", "grand prix", "motocross"]),
        ("Sports", ["soccer", "football", "tennis", "golf", "baseball", "basketball", "hockey", "nba", "fifa", "olympic"]),
        ("Puzzle", ["puzzle", "tetris", "columns", "bomberman"]),
        ("Adventure classics", ["zelda", "metroid", "castlevania", "mega man", "megaman", "sonic", "kirby", "contra"]),
        ("Role playing", ["pokemon", "dragon quest", "final fantasy", "dragon warrior", "fire emblem"]),
    ]

    /// A fixed shuffle, so rows aren't just the titles that start with digits and don't move between visits.
    private static func mix(_ g: Game) -> UInt64 { UInt64(bitPattern: Int64(g.id)) &* 0x9E3779B97F4A7C15 }

    static func build(games: [Game], inLibrary: Set<String>, details: [String: Details], art: Set<Int>) -> [Shelf] {
        func shelf(_ title: String, _ list: [Game]) -> Shelf {
            let mixed = list.sorted { (art.contains($0.id) ? 0 : 1, mix($0)) < (art.contains($1.id) ? 0 : 1, mix($1)) }
            return Shelf(title: title, games: list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                         featured: Array(mixed.prefix(30)))
        }
        var out: [Shelf] = []
        let mine = games.filter { inLibrary.contains($0.path) }
        if !mine.isEmpty { out.append(shelf("In your library", mine)) }
        for (title, words) in themes {
            let list = games.filter { g in let n = g.name.lowercased(); return words.contains { n.contains($0) } }
            if list.count >= 4 { out.append(shelf(title, list)) }
        }
        for (system, list) in Dictionary(grouping: games, by: \.system).sorted(by: { $0.value.count > $1.value.count }) {
            out.append(shelf(name(system), list))
        }
        let genres = Dictionary(grouping: games.filter { details[Vault.key(ps202, $0.path)]?.genre != nil },
                                by: { details[Vault.key(ps202, $0.path)]!.genre! })
        for (genre, list) in genres.sorted(by: { $0.value.count > $1.value.count }).prefix(8) where list.count >= 4 {
            out.append(shelf("Genre: \(genre)", list))
        }
        return out
    }
}

/// A cover: the game's picture, or a coloured card with its name when there isn't one.
struct Cover: View {
    // Passed in: lazy containers on macOS don't reliably hand on environment objects.
    let model: Model
    let refresh: String
    let game: Game
    let width: CGFloat
    let height: CGFloat
    var fetch = false
    @State private var image: NSImage?

    private var tint: Color {
        let hue = Double(game.system.unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 360 }) / 360
        return Color(hue: hue, saturation: 0.65, brightness: 0.45)
    }

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFill().frame(width: width, height: height).blur(radius: 18).opacity(0.5).clipped()
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                LinearGradient(colors: [tint, tint.opacity(0.35)], startPoint: .top, endPoint: .bottom)
                VStack(spacing: 6) {
                    Image(systemName: "gamecontroller.fill").font(.title2).opacity(0.6)
                    Text(game.name).font(.callout.weight(.semibold)).multilineTextAlignment(.center).lineLimit(4)
                    Text(Shelves.name(game.system)).font(.caption2).opacity(0.7)
                }
                .foregroundStyle(.white)
                .padding(8)
            }
        }
        .frame(width: width, height: height)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: "\(game.id) \(game.path) \(refresh)") {
            image = await model.artwork(game, size: Int(max(width, height) * 2), fetch: fetch)
        }
    }
}

struct Card: View {
    let model: Model
    let refresh: String
    let game: Game
    let inLibrary: Bool
    let marked: Bool
    let open: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                Cover(model: model, refresh: refresh, game: game, width: 150, height: 190)
                    .overlay(alignment: .topTrailing) {
                        if marked { badge("trash.fill", .red) } else if inLibrary { badge("checkmark", .green) }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(over ? 0.9 : 0), lineWidth: 2))
                Text(game.name).font(.caption).lineLimit(1).foregroundStyle(over ? Color.white : Color.gray)
            }
            .frame(width: 150)
        }
        .buttonStyle(.plain)
        .scaleEffect(over ? 1.06 : 1)
        .animation(.easeOut(duration: 0.15), value: over)
        .onHover { over = $0 }
        .contextMenu {
            Button("Copy to library") { model.copyToLibrary([game.id]) }
            if marked { Button("Keep") { model.removals.remove(game.id) } }
            else { Button("Mark for removal") { model.removals.insert(game.id) } }
            Button("Find artwork and details") { model.findDetails([game.id], writeCard: false) }
        }
    }

    private func badge(_ icon: String, _ colour: Color) -> some View {
        Image(systemName: icon).font(.caption.bold()).foregroundStyle(.white).padding(5).background(colour, in: Circle()).padding(5)
    }
}

struct LibraryView: View {
    @EnvironmentObject var model: Model
    @State private var list = false
    @State private var search = ""
    @State private var shelves: [Shelf] = []
    @State private var art: Set<Int> = []
    @State private var category: String?    // nil shows the shelves
    @State private var opened: Game?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $list) { Text("Covers").tag(false); Text("List").tag(true) }
                    .pickerStyle(.segmented).frame(width: 150).labelsHidden()
                if !list {
                    TextField("Search all games", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                    Spacer()
                    Text("\(model.games.count) games").foregroundStyle(.secondary)
                    Menu("Library") {
                        Button("Copy all games to library") { model.copyToLibrary(nil) }
                        Button("Find all missing artwork and details") { model.findDetails(nil, writeCard: false) }
                    }
                    .frame(width: 100)
                    .disabled(model.busy || !model.connected)
                } else { Spacer() }
            }
            .padding(10)
            if list { GameListView() }
            else if model.games.isEmpty { empty }
            else { covers }
        }
        .background(Color(white: 0.06))
        .task(id: "\(model.source) \(model.games.count) \(model.artVersion)") { await findArt(); rebuild() }
        .onChange(of: model.inLibrary) { _ in rebuild() }
        .sheet(item: $opened) { g in GameSheet(model: model, game: g) { opened = nil } }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "gamecontroller").font(.system(size: 48)).foregroundStyle(.secondary)
            Text("Open your card or console on the Console page to see your games.").foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func rebuild() {
        shelves = Shelves.build(games: model.games, inLibrary: model.inLibrary, details: model.details, art: art)
    }

    /// Which games have a picture on the card or in the library, so rows can lead with those.
    private func findArt() async {
        let games = model.games, roots = [model.cardRoot, model.gamesFolder].compactMap { $0 }
        art = await Task.detached(priority: .utility) { () -> Set<Int> in
            var have: [String: Set<String>] = [:]
            for system in Set(games.map(\.system)) {
                for root in roots {
                    let folder = root.appendingPathComponent("roms/\(system)/images").path
                    have[system, default: []].formUnion((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
                }
            }
            return Set(games.filter { have[$0.system]?.contains((Vault.artwork($0) as NSString).lastPathComponent) == true }.map(\.id))
        }.value
    }

    @ViewBuilder private var covers: some View {
        let stamp = model.artStamp
        VStack(spacing: 0) {
            if search.isEmpty { chips }
            if !search.isEmpty {
                grid(model.games.filter { $0.name.localizedCaseInsensitiveContains(search) || $0.chinese.contains(search) }, stamp: stamp)
            } else if let shelf = shelves.first(where: { $0.title == category }) {
                grid(shelf.games, stamp: stamp)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        if let hero = shelves.flatMap(\.featured).first(where: { art.contains($0.id) }) ?? shelves.first?.featured.first {
                            banner(hero, stamp: stamp)
                        }
                        ForEach(shelves) { row($0, stamp: stamp) }
                    }
                    .padding(.bottom, 20)
                }
            }
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("Home", nil)
                ForEach(shelves) { chip($0.title, $0.title) }
            }
            .padding(.horizontal, 20).padding(.bottom, 10)
        }
    }

    private func chip(_ title: String, _ value: String?) -> some View {
        Button(title) { category = value }
            .buttonStyle(.plain)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(category == value ? Color.white : Color.white.opacity(0.1), in: Capsule())
            .foregroundStyle(category == value ? Color.black : Color.white)
    }

    private func banner(_ g: Game, stamp: String) -> some View {
        let d = model.details[Vault.key(ps202, g.path)]
        return HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                Text("FEATURED").font(.caption.weight(.heavy)).foregroundStyle(.red)
                Text(g.name).font(.system(size: 34, weight: .heavy)).lineLimit(2)
                Text([Shelves.name(g.system), d?.year, d?.genre].compactMap { $0 }.joined(separator: "  ·  ")).foregroundStyle(.secondary)
                HStack {
                    Button { opened = g } label: { Label("Details", systemImage: "info.circle") }
                        .controlSize(.large).buttonStyle(.borderedProminent).tint(.red)
                    Button("Copy to library") { model.copyToLibrary([g.id]) }.controlSize(.large).disabled(model.busy)
                }
            }
            Spacer()
            Cover(model: model, refresh: stamp, game: g, width: 260, height: 220, fetch: true)
        }
        .padding(28)
        .background(LinearGradient(colors: [Color(red: 0.25, green: 0.04, blue: 0.07), Color(white: 0.06)], startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    private func card(_ g: Game, stamp: String) -> some View {
        Card(model: model, refresh: stamp, game: g, inLibrary: model.inLibrary.contains(g.path),
             marked: model.removals.contains(g.id)) { opened = g }
    }

    private func row(_ shelf: Shelf, stamp: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(shelf.title).font(.title3.weight(.bold))
                Text("\(shelf.games.count)").foregroundStyle(.secondary)
                Spacer()
                Button("See all ›") { category = shelf.title }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(shelf.featured) { card($0, stamp: stamp) }
                }
                .padding(.horizontal, 20).padding(.vertical, 6)
            }
            .frame(height: 225)
        }
    }

    private func grid(_ games: [Game], stamp: String) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 16) {
                ForEach(games) { card($0, stamp: stamp) }
            }
            .padding(20)
        }
    }
}

struct GameSheet: View {
    @ObservedObject var model: Model
    let game: Game
    let close: () -> Void

    var body: some View {
        let d = model.details[Vault.key(ps202, game.path)]
        let marked = model.removals.contains(game.id)
        VStack(spacing: 12) {
            Cover(model: model, refresh: model.artStamp, game: game, width: 380, height: 300, fetch: true)
            Text(game.name).font(.title2.weight(.bold)).multilineTextAlignment(.center)
            Text([Shelves.name(game.system), d?.year, d?.developer, d?.genre].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
            if !game.chinese.isEmpty && game.chinese != game.name { Text(game.chinese).foregroundStyle(.secondary) }
            Text((game.path as NSString).lastPathComponent).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            if model.inLibrary.contains(game.path) { Label("In your library", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            if marked { Text("Marked for removal. Save it on the Changes page.").foregroundStyle(.orange) }
            HStack {
                Button("Copy to library") { model.copyToLibrary([game.id]) }.disabled(model.busy)
                Button(marked ? "Keep" : "Mark for removal") {
                    if marked { model.removals.remove(game.id) } else { model.removals.insert(game.id) }
                }
                Button("Find artwork and details") { model.findDetails([game.id], writeCard: false) }.disabled(model.busy)
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}
