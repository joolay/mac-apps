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

    static func build(games: [Game], inLibrary: Set<String>, details: [String: Details], console: String, art: Set<Int>, fine: Set<String>) -> [Shelf] {
        func shelf(_ title: String, _ list: [Game]) -> Shelf {
            // Games flagged as adult are only shown in their own category.
            let shown = title == Flags.Kind.adult.rawValue ? list : list.filter { Flags.kind($0, fine: fine) != .adult }
            let mixed = shown.sorted { (art.contains($0.id) ? 0 : 1, mix($0)) < (art.contains($1.id) ? 0 : 1, mix($1)) }
            return Shelf(title: title, games: list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                         featured: Array(mixed.prefix(30)))
        }
        var out: [Shelf] = []
        for kind in Flags.Kind.allCases {
            let list = games.filter { Flags.kind($0, fine: fine) == kind }
            if !list.isEmpty { out.append(shelf(kind.rawValue, list)) }
        }
        let mine = games.filter { inLibrary.contains($0.path) }
        if !mine.isEmpty { out.append(shelf("In your library", mine)) }
        for (title, words) in themes {
            let list = games.filter { g in let n = g.name.lowercased(); return words.contains { n.contains($0) } }
            if list.count >= 4 { out.append(shelf(title, list)) }
        }
        for (system, list) in Dictionary(grouping: games, by: \.system).sorted(by: { $0.value.count > $1.value.count }) {
            out.append(shelf(name(system), list))
        }
        let genres = Dictionary(grouping: games.filter { details[Vault.key(console, $0.path)]?.genre != nil },
                                by: { details[Vault.key(console, $0.path)]!.genre! })
        for (genre, list) in genres.sorted(by: { $0.value.count > $1.value.count }).prefix(8) where list.count >= 4 {
            out.append(shelf("Genre: \(genre)", list))
        }
        // Last, so the banner and the top rows aren't foreign releases.
        let foreign = games.filter { Flags.nonEnglish($0) }
        if !foreign.isEmpty { out.append(shelf("Non-English", foreign)) }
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
    var hidden = false    // don't show the picture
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
        .task(id: "\(game.id) \(game.path) \(refresh) \(hidden)") {
            image = hidden ? nil : await model.artwork(game, size: Int(max(width, height) * 2), fetch: fetch)
        }
    }
}

struct Card: View {
    let model: Model
    let refresh: String
    let game: Game
    let inLibrary: Bool
    let marked: Bool
    var mine = false    // showing the library, not a card
    var flag: Flags.Kind?
    let open: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                Cover(model: model, refresh: refresh, game: game, width: 150, height: 190, hidden: flag == .adult)
                    .overlay(alignment: .topLeading) { if flag != nil { badge("exclamationmark", .orange) } }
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
            if mine {
                Button("Add to \(model.console?.name ?? "device")") { model.addToConsole(game) }.disabled(!model.canAdd)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.gamesFolder.appendingPathComponent(game.path)]) }
            } else {
                Button("Copy to library") { model.copyToLibrary([game.id]) }
                if marked { Button("Keep") { model.removals.remove(game.id) } }
                else { Button("Mark for removal") { model.removals.insert(game.id) } }
            }
            Button("Find artwork and details") { model.findDetails([game.id], writeCard: false, mine: mine) }
            if flag != nil { Button("Not a problem: remove the flag") { model.markFine([game]) } }
            if mine { Button("Move to Trash", role: .destructive) { model.trashFromLibrary([game]) } }
        }
    }

    private func badge(_ icon: String, _ colour: Color) -> some View {
        Image(systemName: icon).font(.caption.bold()).foregroundStyle(.white).padding(5).background(colour, in: Circle()).padding(5)
    }
}

/// The Games page: everything in the library, or what is on the open device.
struct GamesPage: View {
    @EnvironmentObject var model: Model
    @State private var chosen: Bool?    // true: library. nil: the device if one is open

    var body: some View {
        let mine = !model.connected || (chosen ?? false)
        VStack(spacing: 0) {
            Picker("", selection: Binding(get: { mine }, set: { chosen = $0 })) {
                Text("My library (\(model.libraryGames.count))").tag(true)
                if model.connected { Text("On \(model.console?.name ?? "device")").tag(false) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 460).padding(.top, 10)
            LibraryView(mine: mine).id(mine)
        }
        .background(Color(white: 0.06))
    }
}

struct LibraryView: View {
    @EnvironmentObject var model: Model
    let mine: Bool
    private var games: [Game] { mine ? model.libraryGames : model.games }
    private var list: Bool { !mine && model.listView }
    private var console: String { mine ? "library" : model.consoleKey }
    @State private var search = ""
    @State private var shelves: [Shelf] = []
    @State private var art: Set<Int> = []
    @State private var category: String?    // nil shows the shelves
    @State private var opened: Game?
    @State private var binning: [Game] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if !mine {
                    Picker("", selection: $model.listView) { Text("Covers").tag(false); Text("List").tag(true) }
                        .pickerStyle(.segmented).frame(width: 150).labelsHidden()
                }
                if !list {
                    TextField("Search all games", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                    Spacer()
                    Text("\(games.count) games").foregroundStyle(.secondary)
                    Menu("Library") {
                        if !mine { Button("Copy all games to library") { model.copyToLibrary(nil) } }
                        Button("Find all missing artwork and details") { model.findDetails(nil, writeCard: false, mine: mine) }
                        Button("Show library in Finder") { NSWorkspace.shared.open(model.library) }
                    }
                    .frame(width: 100)
                    .disabled(model.busy)
                } else { Spacer() }
                Button("Scrape all") { model.scrape(games, mine: mine, boxes: 3, screens: false) }
                    .disabled(model.busy || games.isEmpty)
                    .help("Downloads pictures to choose from. Your own artwork is kept.")
            }
            .padding(10)
            if list { GameListView() }
            else if games.isEmpty { empty }
            else { covers }
        }
        .background(Color(white: 0.06))
        .task(id: "\(model.source) \(games.count) \(model.artVersion)") { await findArt(); rebuild() }
        .onChange(of: model.inLibrary) { _ in rebuild() }
        .onChange(of: model.fine) { _ in rebuild() }
        .confirmationDialog("Move \(binning.count) games from your library to the Trash?",
                            isPresented: Binding(get: { !binning.isEmpty }, set: { if !$0 { binning = [] } })) {
            Button("Move to Trash", role: .destructive) { model.trashFromLibrary(binning) }
        } message: {
            Text("\(binning.prefix(12).map(\.name).joined(separator: "\n"))\(binning.count > 12 ? "\n…" : "")\n\nYou can get them back from the Trash.")
        }
        .sheet(item: $opened) { g in GameSheet(model: model, game: g, mine: mine) { opened = nil } }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "gamecontroller").font(.system(size: 48)).foregroundStyle(.secondary)
            Text(mine ? "Your library is empty. Open a device on the Console page and copy games to it." : "No games found on this card.").foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func rebuild() {
        shelves = Shelves.build(games: games, inLibrary: mine ? [] : model.inLibrary, details: model.details, console: console, art: art, fine: model.fine)
    }

    /// Which games have a picture on the card or in the library, so rows can lead with those.
    private func findArt() async {
        let games = games, roots = [mine ? nil : model.cardRoot, model.gamesFolder].compactMap { $0 }
        let library = model.library
        art = await Task.detached(priority: .utility) { () -> Set<Int> in
            let scraped = ArtChoices.scraped(library)
            var have: [String: Set<String>] = [:]
            // The picture folders beside the games, each listed once.
            let folders = Set(games.map { ($0.path as NSString).deletingLastPathComponent } + games.map { ($0.shelfPath as NSString).deletingLastPathComponent })
            for folder in folders {
                for root in roots {
                    let images = root.appendingPathComponent("\(folder)/images").path
                    have[folder, default: []].formUnion((try? FileManager.default.contentsOfDirectory(atPath: images)) ?? [])
                }
            }
            return Set(games.filter { g in
                let name = (Vault.artwork(g) as NSString).lastPathComponent
                return scraped.contains(ArtChoices.key(g.system, g.path)) ||
                    [g.path, g.shelfPath].contains { have[($0 as NSString).deletingLastPathComponent]?.contains(name) == true }
            }.map(\.id))
        }.value
    }

    @ViewBuilder private var covers: some View {
        let stamp = model.artStamp
        VStack(spacing: 0) {
            if search.isEmpty { chips }
            if !search.isEmpty {
                grid(games.filter { $0.name.localizedCaseInsensitiveContains(search) || $0.chinese.contains(search) }, stamp: stamp)
            } else if let shelf = shelves.first(where: { $0.title == category }) {
                if Flags.Kind(rawValue: shelf.title) != nil { review(shelf.games) }
                grid(shelf.games, stamp: stamp)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        let rows = shelves.filter { Flags.Kind(rawValue: $0.title) == nil }
                        if let hero = rows.flatMap(\.featured).first(where: { art.contains($0.id) && Flags.kind($0, fine: model.fine) == nil && !Flags.nonEnglish($0) }) {
                            banner(hero, stamp: stamp)
                        }
                        ForEach(rows) { row($0, stamp: stamp) }
                    }
                    .padding(.bottom, 20)
                }
            }
        }
    }

    private func review(_ games: [Game]) -> some View {
        HStack {
            Text("Flagged from their names only. Check each one; right-click a game to remove its flag.").foregroundStyle(.orange)
            Spacer()
            if mine {
                Button("Move all to Trash…", role: .destructive) { binning = games }
            } else {
                Button("Mark all \(games.count) for removal") { model.removals.formUnion(games.map(\.id)) }
                    .help("Nothing is removed until you save on the Changes page")
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 4)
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
        let d = model.details[Vault.key(console, g.path)]
        return HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                Text("FEATURED").font(.caption.weight(.heavy)).foregroundStyle(.red)
                Text(g.name).font(.system(size: 34, weight: .heavy)).lineLimit(2)
                Text([Shelves.name(g.system), d?.year, d?.genre].compactMap { $0 }.joined(separator: "  ·  ")).foregroundStyle(.secondary)
                HStack {
                    Button { opened = g } label: { Label("Details", systemImage: "info.circle") }
                        .controlSize(.large).buttonStyle(.borderedProminent).tint(.red)
                    if !mine { Button("Copy to library") { model.copyToLibrary([g.id]) }.controlSize(.large).disabled(model.busy) }
                }
            }
            Spacer()
            Cover(model: model, refresh: stamp, game: g, width: 260, height: 220, fetch: true)
        }
        .padding(28)
        .background(LinearGradient(colors: [Color(red: 0.25, green: 0.04, blue: 0.07), Color(white: 0.06)], startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    private func card(_ g: Game, stamp: String) -> some View {
        Card(model: model, refresh: stamp, game: g, inLibrary: !mine && model.inLibrary.contains(g.path),
             marked: !mine && model.removals.contains(g.id), mine: mine, flag: Flags.kind(g, fine: model.fine)) { opened = g }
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
    var mine = false
    let close: () -> Void

    var body: some View {
        let d = model.details[Vault.key(mine ? "library" : model.consoleKey, game.path)]
        let marked = !mine && model.removals.contains(game.id)
        let flag = Flags.kind(game, fine: model.fine)
        VStack(spacing: 12) {
            Cover(model: model, refresh: model.artStamp, game: game, width: 380, height: 300, fetch: true, hidden: flag == .adult)
            if let flag {
                HStack {
                    Label(flag.rawValue, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Button("Not a problem") { model.markFine([game]) }
                }
            }
            if flag != .adult { ArtPicker(model: model, game: game, mine: mine) }
            Text(game.name).font(.title2.weight(.bold)).multilineTextAlignment(.center)
            Text([Shelves.name(game.system), d?.year, d?.developer, d?.genre].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
            if !game.chinese.isEmpty && game.chinese != game.name { Text(game.chinese).foregroundStyle(.secondary) }
            Text((game.path as NSString).lastPathComponent).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            if !mine && model.inLibrary.contains(game.path) { Label("In your library", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            if marked { Text("Marked for removal. Save it on the Changes page.").foregroundStyle(.orange) }
            HStack {
                if mine {
                    Button("Add to \(model.console?.name ?? "device")") { model.addToConsole(game); close() }.disabled(!model.canAdd || model.busy)
                } else {
                    Button("Copy to library") { model.copyToLibrary([game.id]) }.disabled(model.busy)
                    Button(marked ? "Keep" : "Mark for removal") {
                        if marked { model.removals.remove(game.id) } else { model.removals.insert(game.id) }
                    }
                }
                Button("Find artwork and details") { model.findDetails([game.id], writeCard: false, mine: mine) }.disabled(model.busy)
                if mine { Button("Move to Trash", role: .destructive) { model.trashFromLibrary([game]); close() } }
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}
