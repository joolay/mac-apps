import SwiftUI

/// How a console keeps its games. Worked out from its card, never assumed.
enum Layout: String, Codable, Sendable {
    case android, easyroms, gamestick, vamanos

    /// The game list file on the card, if this kind of console has one.
    var listFile: String? {
        switch self {
        case .android: return "gameconsole.db"
        case .gamestick: return "game/games.db"
        case .easyroms, .vamanos: return nil
        }
    }

    var title: String {
        switch self {
        case .android: return "Android menu"
        case .easyroms: return "EASYROMS folders"
        case .gamestick: return "RetroArch stick"
        case .vamanos: return "vamanOS (EmulationStation)"
        }
    }

    var features: [String] {
        switch self {
        case .android: return ["Games are listed in the menu's own database (gameconsole.db).", "Add and remove games, then reload the menu over Wi-Fi or USB.",
                               "Card, console and firmware backups, and the Wi-Fi companion."]
        case .easyroms: return ["Games are files in one folder per system; the console reads the folders when it starts.",
                                "Add and remove games with the card in your Mac. Removed games are kept in your library.", "Whole card backup."]
        case .gamestick: return ["Games are listed in game/games.db and run by RetroArch cores on the card.",
                                 "See, copy and remove games. Adding new games isn't supported yet.", "Game list and whole card backups."]
        case .vamanos: return ["Games are files in roms/<system>; EmulationStation reads the folders when it starts.",
                               "Add and remove games with the card in your Mac, or over Wi-Fi/USB with the console on.",
                               "Saves, states and screenshots live under ps202/ and are left alone.", "Card, console and firmware backups, and the Wi-Fi companion."]
        }
    }

    /// Folder names used by consoles, and the one name the library uses for each system.
    static let systems: [String: String] = [
        "nes": "nes", "fc": "nes", "famicom": "nes", "snes": "snes", "sfc": "snes", "gb": "gb", "gbc": "gbc", "gba": "gba",
        "genesis": "megadrive", "megadrive": "megadrive", "md": "megadrive", "mastersystem": "sms", "sms": "sms", "gamegear": "gamegear",
        "psx": "psx", "ps1": "psx", "psp": "psp", "n64": "n64", "nds": "nds", "arcade": "arcade", "mame": "arcade", "fbneo": "arcade",
        "cps": "arcade", "cps1": "cps1", "cps2": "cps2", "cps3": "cps3", "neogeo": "neogeo", "atari": "atari2600", "atari2600": "atari2600",
        "atari7800": "atari7800", "pcengine": "pcengine", "ngp": "ngpc", "ngpc": "ngpc", "wonderswan": "wonder", "wonderswancolor": "wonder",
        "dreamcast": "dreamcast", "saturn": "saturn", "segacd": "segacd", "sega32x": "32x", "scummvm": "scummvm", "dos": "dos", "pico-8": "pico8"]

    static func system(_ folder: String) -> String { systems[folder.lowercased()] ?? folder.lowercased() }

    static func detect(_ root: URL) -> Layout? {
        let fm = FileManager.default
        func has(_ rel: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(rel).path) }
        if has("gameconsole.db") { return .android }
        if has("game/games.db") { return .gamestick }
        // vamanOS keeps its own folders at the card's root (ps202/, retroarch/) with the games nested
        // one level under roms/, rather than the system folders sitting at the root themselves.
        if has("ps202/cache") || has("retroarch/cores") || has("Android/data/com.ps202.nayamamarshe.emulationstation") { return .vamanos }
        let known = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).filter { systems[$0.lowercased()] != nil }
        if known.count >= 3 || (root.lastPathComponent.uppercased().hasPrefix("EASYROMS") && !known.isEmpty) { return .easyroms }
        return nil
    }
}

/// A device model to pick from: a name and how to draw it.
struct Preset: Identifiable, Hashable {
    enum Form { case sticks, upright, wide, tvStick }
    let id: String
    let name: String
    let form: Form
    let hue: Double, saturation: Double, brightness: Double
    var clear = false
    var colour: Color { Color(hue: hue, saturation: saturation, brightness: brightness) }

    private static func p(_ id: String, _ name: String, _ form: Form, _ h: Double, _ s: Double, _ b: Double, _ clear: Bool = false) -> Preset {
        Preset(id: id, name: name, form: form, hue: h, saturation: s, brightness: b, clear: clear)
    }

    static let all: [Preset] = [
        p("r36s-purple", "R36S Translucent Purple", .sticks, 0.76, 0.65, 0.75, true),
        p("r36s-green", "R36S Translucent Green", .sticks, 0.36, 0.65, 0.65, true),
        p("r36s-blue", "R36S Translucent Blue", .sticks, 0.58, 0.70, 0.80, true),
        p("r36s-smoke", "R36S Translucent Black", .sticks, 0.65, 0.10, 0.35, true),
        p("r36s-clear", "R36S Translucent White", .sticks, 0.58, 0.08, 0.95, true),
        p("r36s-black", "R36S Black", .sticks, 0.65, 0.08, 0.22),
        p("r36s-white", "R36S White", .sticks, 0.10, 0.04, 0.92),
        p("r36s-yellow", "R36S Yellow", .sticks, 0.13, 0.85, 0.95),
        p("gamestick-4k-lite", "GameStick 4K Lite", .tvStick, 0.65, 0.10, 0.25),
        p("gamestick-m8", "Game Stick 4K (M8)", .tvStick, 0.60, 0.55, 0.40),
        p("r35s", "R35S", .sticks, 0.65, 0.08, 0.30),
        p("r36h", "R36H", .wide, 0.76, 0.40, 0.55, true),
        p("rg35xx", "Anbernic RG35XX", .upright, 0.10, 0.06, 0.80),
        p("rg35xxh", "Anbernic RG35XX H", .wide, 0.65, 0.08, 0.30),
        p("rg40xxh", "Anbernic RG40XX H", .wide, 0.58, 0.45, 0.55),
        p("miyoo-mini-plus", "Miyoo Mini Plus", .upright, 0.65, 0.05, 0.55),
        p("trimui-smart-pro", "TrimUI Smart Pro", .wide, 0.0, 0.0, 0.18),
        p("rgb30", "Powkiddy RGB30", .upright, 0.52, 0.55, 0.60),
        p("handheld", "Other handheld", .wide, 0.08, 0.55, 0.65),
        p("stick", "Other TV stick", .tvStick, 0.0, 0.55, 0.45),
    ]

    static func find(_ id: String) -> Preset { all.first { $0.id == id } ?? all[0] }
}

/// A device the user has.
struct ConsoleProfile: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var preset: String
    var layout: Layout

    /// Written into backup names, so one device's backup is never put on another.
    var tag: String { id == "ps202" ? "PS202" : id.uppercased() }

    static let builtIn = [
        ConsoleProfile(id: "ps202", name: "R36S Purple (PS202)", preset: "r36s-purple", layout: .android),
        ConsoleProfile(id: "y3506", name: "R36S Green (Y3506)", preset: "r36s-green", layout: .easyroms),
        ConsoleProfile(id: "gs4k", name: "GameStick 4K Lite", preset: "gamestick-4k-lite", layout: .gamestick),
    ]

    static func load(_ library: URL) -> [ConsoleProfile] {
        let file = library.appendingPathComponent("consoles.json")
        let saved = (try? JSONDecoder().decode([ConsoleProfile].self, from: Data(contentsOf: file))) ?? []
        // A saved entry for a built-in device's id overrides it (e.g. its layout changed to vamanos);
        // anything else saved is a custom added device.
        let byId = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let merged = builtIn.map { byId[$0.id] ?? $0 }
        let custom = saved.filter { s in !builtIn.contains { $0.id == s.id } }
        return merged + custom
    }

    static func save(_ list: [ConsoleProfile], _ library: URL) throws {
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        // Only keep entries that differ from the hardcoded built-in defaults, or aren't built-in at all.
        try JSONEncoder().encode(list.filter { !builtIn.contains($0) })
            .write(to: library.appendingPathComponent("consoles.json"), options: .atomic)
    }
}

/// The small file JoolzArcade keeps on each card: which device it belongs to, and the choices made for it.
struct CardSettings: Codable {
    var console: ConsoleProfile
    var listView = false
    var removeFiles = false

    static let name = ".joolzarcade.json"

    static func read(_ root: URL) -> CardSettings? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(CardSettings.self, from: data)
    }

    func write(_ root: URL) throws { try JSONEncoder().encode(self).write(to: root.appendingPathComponent(Self.name)) }
}

enum Volumes {
    /// Drives and cards plugged in, without the Mac's own disk.
    static func mounted() -> [URL] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? [])
            .filter { $0.path != "/" && !$0.path.hasPrefix("/System") }
    }
}

// MARK: Pictures of the devices (drawn here, so nothing is copied from a maker)

struct DeviceArt: View {
    let preset: Preset
    var height: CGFloat = 110

    var body: some View {
        Canvas { context, size in
            let k = size.height / 150
            context.scaleBy(x: k, y: k)
            draw(context)
        }
        .frame(width: height * 1.2, height: height)
    }

    private func draw(_ c: GraphicsContext) {
        let shell = preset.colour.opacity(preset.clear ? 0.62 : 1)
        let dark = Color.black.opacity(0.82), button = Color(white: preset.brightness > 0.85 ? 0.35 : 0.88)
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
            Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r)
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) }
        func body(_ path: Path) {
            c.fill(path, with: .color(shell))
            if preset.clear {   // the insides showing through
                var inside = c
                inside.clip(to: path)
                for i in 0..<9 {
                    let x = CGFloat(10 + (i * 47) % 160), y = CGFloat(12 + (i * 31) % 125)
                    inside.stroke(box(x, y, 26, 14, 2), with: .color(.white.opacity(0.22)), lineWidth: 1)
                    inside.fill(dot(x + 34, y + 6, 2), with: .color(.white.opacity(0.3)))
                }
            }
            c.stroke(path, with: .color(.white.opacity(0.45)), lineWidth: 2)
        }
        func screen(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            c.fill(box(x - 4, y - 4, w + 8, h + 8, 6), with: .color(dark))
            c.fill(box(x, y, w, h, 3), with: .linearGradient(Gradient(colors: [Color(red: 0.16, green: 0.22, blue: 0.4), .black]),
                                                             startPoint: CGPoint(x: x, y: y), endPoint: CGPoint(x: x + w, y: y + h)))
        }
        func cross(_ x: CGFloat, _ y: CGFloat) {
            c.fill(box(x - 12, y - 4, 24, 8, 2), with: .color(button))
            c.fill(box(x - 4, y - 12, 8, 24, 2), with: .color(button))
        }
        func four(_ x: CGFloat, _ y: CGFloat) {
            for (dx, dy) in [(0.0, -9.0), (9.0, 0.0), (0.0, 9.0), (-9.0, 0.0)] { c.fill(dot(x + dx, y + dy, 4.5), with: .color(button)) }
        }
        func thumb(_ x: CGFloat, _ y: CGFloat) {
            c.fill(dot(x, y, 10), with: .color(dark))
            c.stroke(dot(x, y, 6), with: .color(.white.opacity(0.35)), lineWidth: 1.5)
        }
        switch preset.form {
        case .sticks:
            body(box(45, 3, 90, 144, 14))
            screen(56, 14, 68, 52)
            cross(68, 90); four(112, 90); thumb(72, 122); thumb(108, 122)
        case .upright:
            body(box(45, 3, 90, 144, 14))
            screen(56, 14, 68, 60)
            cross(70, 106); four(111, 106)
            c.fill(box(77, 130, 11, 4, 2), with: .color(button)); c.fill(box(93, 130, 11, 4, 2), with: .color(button))
        case .wide:
            body(box(4, 32, 172, 88, 24))
            screen(52, 43, 76, 58)
            cross(27, 60); thumb(28, 94); four(153, 60); thumb(152, 94)
        case .tvStick:
            c.fill(box(52, 8, 20, 22, 2), with: .color(Color(white: 0.7)))
            body(box(36, 30, 52, 74, 10))
            c.fill(dot(62, 88, 3), with: .color(.green))
            var pad = box(66, 96, 108, 46, 23)
            pad.addPath(box(72, 118, 24, 28, 12)); pad.addPath(box(144, 118, 24, 28, 12))
            body(pad)
            cross(89, 119); four(151, 119); thumb(112, 128); thumb(130, 128)
        }
    }
}

// MARK: The device picker

struct DeviceStrip: View {
    @EnvironmentObject var model: Model
    @State private var adding = false

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                ForEach(model.consoles) { p in tile(p) }
                Button { adding = true } label: {
                    VStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill").font(.system(size: 34)).frame(height: 100)
                        Text("Add device").font(.callout.weight(.medium))
                        Text(" ").font(.caption2)
                    }
                    .frame(width: 150).padding(8)
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5])).foregroundStyle(.secondary))
                }
                .buttonStyle(.plain)
            }
            .padding(14)
        }
        .background(Color(white: 0.09))
        .disabled(model.busy)
        .sheet(isPresented: $adding) { AddDeviceView(model: model) { adding = false } }
    }

    private func tile(_ p: ConsoleProfile) -> some View {
        let on = model.selected == p.id
        let loaded = on && model.connected
        return Button { model.select(on ? nil : p.id) } label: {
            VStack(spacing: 8) {
                DeviceArt(preset: Preset.find(p.preset), height: 100)
                Text(p.name).font(.callout.weight(.medium)).lineLimit(1)
                Label(loaded ? "Loaded" : p.layout.title, systemImage: loaded ? "checkmark.circle.fill" : "sdcard")
                    .font(.caption2).foregroundStyle(loaded ? Color.green : Color.secondary)
            }
            .frame(width: 150).padding(8)
            .background(on ? Color.accentColor.opacity(0.22) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(on ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !ConsoleProfile.builtIn.contains(where: { $0.id == p.id }) {
                Button("Remove this device (backups and games stay)") { model.forget(p.id) }
            }
        }
    }
}

/// Pick the model, then let the card or USB show how it stores its games.
struct AddDeviceView: View {
    @ObservedObject var model: Model
    let close: () -> Void
    @State private var preset: Preset?
    @State private var name = ""
    @State private var volumes: [URL] = []
    @State private var card: URL?
    @State private var layout: Layout?
    @State private var problem = ""
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a device").font(.title2.weight(.bold))
            if let preset { connect(preset) } else { choose }
            HStack {
                if preset != nil { Button("Back") { preset = nil; layout = nil; card = nil; problem = "" } }
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                if let preset, let layout {
                    Button("Add") {
                        model.add(name: name.isEmpty ? preset.name : name, preset: preset.id, layout: layout, card: card)
                        close()
                    }
                    .keyboardShortcut(.defaultAction).disabled(model.busy)
                }
            }
        }
        .padding(20)
        .frame(width: 720, height: 560)
    }

    private var choose: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 12)], spacing: 12) {
                ForEach(Preset.all) { p in
                    Button { preset = p; name = p.name; volumes = Volumes.mounted() } label: {
                        VStack(spacing: 6) {
                            DeviceArt(preset: p, height: 90)
                            Text(p.name).font(.caption).multilineTextAlignment(.center).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity).padding(8)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private func connect(_ p: Preset) -> some View {
        HStack(alignment: .top, spacing: 20) {
            DeviceArt(preset: p, height: 150)
            VStack(alignment: .leading, spacing: 10) {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                Text("How is it connected? The app works out how it stores games.").foregroundStyle(.secondary)
                ForEach(volumes, id: \.self) { v in Button("Card or drive “\(v.lastPathComponent)”") { look(v) } }
                HStack {
                    Button("Choose a card folder…") { pick() }
                    Button("Look again") { volumes = Volumes.mounted() }
                    Button("Check USB") { usb() }.disabled(!model.adbReady || checking)
                    if checking { ProgressView().controlSize(.small) }
                }
                if !problem.isEmpty { Text(problem).foregroundStyle(.orange).textSelection(.enabled) }
                if let layout {
                    Label("Found: \(layout.title)", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.headline)
                    ForEach(layout.features, id: \.self) { Text("• \($0)") }
                }
            }
        }
        Spacer()
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: "/Volumes")
        panel.message = "Choose the device's game card"
        if panel.runModal() == .OK, let url = panel.url { look(url) }
    }

    private func look(_ url: URL) {
        card = url; layout = Layout.detect(url); problem = ""
        if layout == nil {
            let top = ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted().prefix(60)
            let report = "JoolzArcade didn't recognise “\(url.lastPathComponent)”. Top level: \(top.joined(separator: ", "))"
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)
            problem = "I don't recognise how this card stores games. A report was copied: paste it to Claude. A card with a BOOT part needs its EASYROMS part chosen."
        } else if let known = CardSettings.read(url)?.console, model.consoles.contains(where: { $0.id == known.id }) {
            problem = "This card already belongs to \(known.name). Adding moves it to the new device."
        }
    }

    private func usb() {
        guard let adb = ADB.find() else { return }
        checking = true; problem = ""; card = nil; layout = nil
        Task {
            do {
                let serial = try await Task.detached { try adb.console() }.value
                let vaman = await Task.detached { adb.isVamanOS(serial) }.value
                layout = vaman ? .vamanos : .android
            } catch {
                problem = "\(error.localizedDescription) Only Android consoles can be checked by USB; for others, put the card in your Mac."
            }
            checking = false
        }
    }
}
