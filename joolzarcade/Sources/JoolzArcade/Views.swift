import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case console = "Console", games = "Games", support = "Support files", changes = "Changes", backups = "Backups", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .console: return "gamecontroller"
        case .games: return "square.grid.2x2"
        case .changes: return "checklist"
        case .support: return "folder"
        case .backups: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var updater: Updater
    @State private var page: Page = CommandLine.arguments.contains("--uitest") ? .games : .console

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: Binding(get: { page }, set: { page = $0 ?? .console })) { p in
                Label(p == .changes && model.pending > 0 ? "\(p.rawValue) (\(model.pending))" : p.rawValue, systemImage: p.icon).tag(p)
            }
            .navigationSplitViewColumnWidth(180)
        } detail: {
            VStack(spacing: 0) {
                Group {
                    switch page {
                    case .console: ConsoleView()
                    case .games: GamesPage()
                    case .changes: ChangesView()
                    case .support: SupportView()
                    case .backups: BackupsView()
                    case .settings: SettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                HStack {
                    if let p = model.progress {
                        ProgressView(value: p).frame(width: 160)
                        Text("\(Int(min(max(p, 0), 1) * 100))%").monospacedDigit()
                        Button("Stop") { model.stopJob() }
                    } else if model.busy { ProgressView().controlSize(.small) }
                    Text(updater.status.isEmpty ? model.message : updater.status).lineLimit(2).textSelection(.enabled)
                    Spacer()
                    Text(model.source).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(10)
            }
        }
        .onChange(of: model.showConsolePage) { show in if show { page = .console } }
        .frame(minWidth: 900, minHeight: 560)
        .preferredColorScheme(.dark)
    }
}

struct ConsoleView: View {
    @EnvironmentObject var model: Model
    @State private var confirmReload = false
    @State private var confirmRemove = false
    @State private var confirmVamanInstall = false
    @State private var confirmVamanRestore = false
    @State private var showPrepareCard = false

    var body: some View {
        VStack(spacing: 0) {
            DeviceStrip()
            Divider()
            form
        }
    }

    @ViewBuilder private var sections: some View {
        if let device = model.console {
            Section("1. Open \(device.name)") {
                Button("Card in my Mac…") { model.chooseCard() }
                Text("Its card opens by itself when it's in the Mac.").foregroundStyle(.secondary)
                if model.isAndroid {
                    Button("Card in the console (USB)") { model.connectConsole() }.disabled(!model.adbReady)
                }
                Button("Prepare a new SD card…") { showPrepareCard = true }
            }
            Section("2. Make changes") {
                ForEach(device.layout.features, id: \.self) { Text($0) }
            }
            if model.isAndroid { android }
        } else {
            Section { Text("Pick a device above. Your game library is on the Games page at any time.") }
        }
    }

    @ViewBuilder private var android: some View {
        Section("Wi-Fi companion") {
            if let c = model.companion {
                HStack {
                    Label("Console online at \(c.host)", systemImage: "circle.fill").foregroundStyle(.green)
                    Spacer()
                    Button("Connect over Wi-Fi") { model.openOverWifi() }
                }
            } else {
                Label("No console seen on your Wi-Fi", systemImage: "circle").foregroundStyle(.secondary)
            }
            Button("Install companion on the console (cable)") { model.installCompanion() }.disabled(!model.adbReady)
            Button("Check the Wi-Fi link (plug the cable in too if you can)") { model.checkWifi() }
            Button("Remove companion from the console…", role: .destructive) { confirmRemove = true }.disabled(!model.adbReady)
            Text("It starts with the console and is all you need to manage games over Wi-Fi. Installing and removing it need the cable.")
        }
        if !model.isVamanOS {
            Section("Launcher (the console's menu)") {
                Text("The changed launcher opens JoolzArcade from its Wi-Fi settings item, for Reload game menu. The maker's launcher stays on the console underneath.")
                Button("Install JoolzArcade launcher… (cable)") { model.installLauncher() }.disabled(!model.adbReady)
                Button("Restore original launcher") { model.restoreLauncher() }.disabled(!model.adbReady && model.companion == nil)
            }
            Section("3. Reload the console") {
                Text("With the card in the console, this makes its menu read the new list, over Wi-Fi or the cable. The console's JoolzArcade app has the same button.")
                Button("Reload menu on console") { confirmReload = true }.disabled(!model.adbReady && model.companion == nil)
                if model.needsReload { Text("Your changes are on the card but the menu hasn't reloaded yet.").foregroundStyle(.orange) }
            }
        } else {
            Section("3. Reload the console") {
                Text("EmulationStation re-scans roms/ itself when it starts, or from its own menu — JoolzArcade doesn't need to trigger that.")
            }
        }
        Section("vamanOS (official firmware)") {
            if model.vamanInstalled {
                Label("vamanOS is installed on this console.", systemImage: "checkmark.circle").foregroundStyle(.green)
                Text("EmulationStation and RetroArch replace the maker's menu. Restoring the boot area below only undoes the root/boot change; EmulationStation, RetroArch and the other files vamanOS added stay on the card.")
                    .foregroundStyle(.secondary)
                Button("Restore original boot (undo root)…", role: .destructive) { confirmVamanRestore = true }.disabled(!model.adbReady)
            } else {
                Text("The official vamanOS firmware, by Nayam Amarshe, made for this exact device: EmulationStation with game lists and artwork, RetroArch, and a few tuned settings. Only offered for a matching R36S PS202 (build PS202_00001); any other device is left untouched. It backs up the boot area first and pauses for its own typed confirmation before changing anything.")
                    .foregroundStyle(.secondary)
                Button("Update to vamanOS…") { confirmVamanInstall = true }.disabled(!model.adbReady)
            }
        }
        if model.adbReady {
            Section("Wireless debugging (only to reload the menu or take screenshots without the cable)") {
                Button("Switch it on (cable plugged in)") { model.enableWifi() }
                HStack {
                    TextField("Console address", text: $model.wifiAddress)
                    Button("Link without cable") { model.connectWifi() }
                }
                Text("It switches off whenever the console restarts.")
            }
        }
        Section("Tools") {
            if model.adbReady {
                Button("Take a screenshot of the console") { model.screenshot() }
                Button("Test Bluetooth") { model.testBluetooth() }
            } else {
                Button("Install adb (Google platform-tools)") { model.installADB() }
                Text("Needed to talk to the console. Downloading it accepts Google's Android SDK terms.")
            }
        }
    }

    private var form: some View {
        Form { sections }
        .formStyle(.grouped)
        .disabled(model.busy)
        .confirmationDialog("Remove the companion from the console?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { model.removeCompanion() }
        } message: {
            Text("Only the JoolzArcade companion app is removed. Games and saves are not touched. Plug the console in by cable first.")
        }
        .confirmationDialog("Reload the console's menu?", isPresented: $confirmReload) {
            Button("Reset menu and reload", role: .destructive) { model.reloadMenu() }
        } message: {
            Text("This clears the menu app's data: favourites, play history and menu settings such as language and theme are reset. Game files and saves on the card are not touched.")
        }
        .confirmationDialog("Install vamanOS on this console?", isPresented: $confirmVamanInstall) {
            Button("Check and install", role: .destructive) { model.updateToVamanOS() }
        } message: {
            Text("Only goes ahead if this console reports the R36S PS202, build PS202_00001; any other device is left alone. vamanOS backs up the boot area, replaces the menu with EmulationStation and RetroArch, and removes the maker's launcher and a few unused system apps. ROMs, saves and save states are not touched. You'll see its own confirmation code in a moment, before anything is written.")
        }
        .confirmationDialog("Restore the original boot area?", isPresented: $confirmVamanRestore) {
            Button("Restore", role: .destructive) { model.restoreVamanBoot() }
        } message: {
            Text("Puts back the boot image saved from this console before vamanOS, and removes root. EmulationStation, RetroArch and the other files stay on the card; put your own launcher back afterwards if you want it.")
        }
        .sheet(isPresented: Binding(get: { model.vamanConfirm != nil }, set: { if !$0 { model.cancelVaman() } })) {
            if let token = model.vamanConfirm {
                VStack(alignment: .leading, spacing: 14) {
                    Text("vamanOS's own confirmation").font(.headline)
                    Text("This is the code the vamanOS installer itself is asking for before it changes the console. It isn't asking anything further of you here; press Confirm to type it in, or Cancel to stop now with nothing changed.")
                    Text(token).font(.system(.title2, design: .monospaced)).textSelection(.enabled)
                    HStack {
                        Spacer()
                        Button("Cancel") { model.cancelVaman() }
                        Button("Confirm") { model.confirmVaman() }.keyboardShortcut(.defaultAction)
                    }
                }
                .padding(20)
                .frame(width: 440)
            }
        }
        .sheet(isPresented: $showPrepareCard) {
            if let device = model.console { PrepareCardView(profile: device) }
        }
    }
}

struct PrepareCardView: View {
    @EnvironmentObject var model: Model
    let profile: ConsoleProfile
    @Environment(\.dismiss) private var dismiss
    @State private var disks: [CardPrep.Disk] = []
    @State private var chosen: CardPrep.Disk?
    @State private var exFAT = false
    @State private var copyLibrary = true
    @State private var confirmErase = false
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Prepare a new SD card for \(profile.name)").font(.headline)
            Text(profile.layout == .easyroms
                 ? "Erases the card and lays out a BOOT and an EASYROMS partition, the way this device expects."
                 : "Erases the card and lays out one games partition, the way this device expects.")
                .foregroundStyle(.secondary)
            if loading {
                ProgressView("Looking for cards…").frame(maxWidth: .infinity)
            } else if disks.isEmpty {
                Text("No external card found. Put the blank SD card in a reader (or the console, in USB storage mode) and open this again.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Card", selection: $chosen) {
                    Text("Choose…").tag(CardPrep.Disk?.none)
                    ForEach(disks) { d in Text("\(d.name) — \(d.size)").tag(Optional(d)) }
                }
                if profile.layout != .easyroms {
                    Picker("Format", selection: $exFAT) {
                        Text("FAT32 (most compatible)").tag(false)
                        Text("exFAT (cards over 32 GB, if the device supports it)").tag(true)
                    }
                }
                Toggle("Copy my library's games onto it afterwards", isOn: $copyLibrary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Erase and prepare…", role: .destructive) { confirmErase = true }
                    .disabled(chosen == nil).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task { disks = (try? CardPrep.disks()) ?? []; loading = false }
        .confirmationDialog("Erase \(chosen?.name ?? "this card") (\(chosen?.size ?? ""))?", isPresented: $confirmErase) {
            Button("Erase and prepare", role: .destructive) {
                if let d = chosen { model.prepareCard(disk: d, for: profile.id, exFAT: exFAT, copyLibrary: copyLibrary) }
                dismiss()
            }
        } message: {
            Text("Everything on \(chosen?.name ?? "this card") is permanently deleted, and it's laid out fresh for \(profile.name). Make sure this is the blank card, not anything else plugged in.")
        }
    }
}

struct GameListView: View {
    @EnvironmentObject var model: Model
    @State private var search = ""
    @State private var system = "All"
    @State private var only = "All"
    @State private var selection: Set<Int> = []

    private var shown: [Game] {
        model.games.filter {
            (system == "All" || $0.system == system) &&
            (only == "All" || (only == "Non-English" ? Flags.nonEnglish($0) : Flags.kind($0, fine: model.fine)?.rawValue == only)) &&
            (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.chinese.contains(search) || $0.path.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        let rows = shown
        let stamp = model.artStamp
        VStack(spacing: 8) {
            HStack {
                Picker("System", selection: $system) {
                    Text("All").tag("All")
                    ForEach(model.systems, id: \.self) { Text($0).tag($0) }
                }
                .frame(width: 200)
                Picker("Show", selection: $only) {
                    Text("All").tag("All")
                    Text("Non-English").tag("Non-English")
                    ForEach(Flags.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                }
                .frame(width: 240)
                TextField("Search", text: $search)
                Text("\(rows.count) games")
            }
            HStack(alignment: .top, spacing: 10) {
            Table(rows, selection: $selection) {
                TableColumn("") { g in Image(systemName: model.removals.contains(g.id) ? "trash.fill" : "circle.fill")
                    .foregroundStyle(model.removals.contains(g.id) ? Color.red : Color.clear) }.width(22)
                TableColumn("Art") { g in Thumbnail(model: model, refresh: stamp, game: g, size: 36) }.width(40)
                TableColumn("In library") { g in Text(model.inLibrary.contains(g.path) ? "✓" : "") }.width(70)
                TableColumn("Name", value: \.name)
                TableColumn("System", value: \.system).width(100)
                TableColumn("Flag") { g in Text(Flags.kind(g, fine: model.fine)?.rawValue ?? "").foregroundStyle(.orange) }.width(150)
                TableColumn("File", value: \.path)
            }
            PreviewPanel(game: selection.first.flatMap { id in model.games.first { $0.id == id } })
            }
            HStack {
                Menu("Find missing artwork and details") {
                    Button("Selected games, save to library") { model.findDetails(selection, writeCard: false) }.disabled(selection.isEmpty)
                    Button("Selected games, also put pictures on the card") { model.findDetails(selection, writeCard: true) }.disabled(selection.isEmpty || !model.isCard)
                    Divider()
                    Button("All games, save to library") { model.findDetails(nil, writeCard: false) }
                    Button("All games, also put pictures on the card") { model.findDetails(nil, writeCard: true) }.disabled(!model.isCard)
                }
                .frame(width: 290)
                Spacer()
            }
            HStack {
                Button("Mark for removal") { model.removals.formUnion(selection) }.disabled(selection.isEmpty)
                Button("Keep") { model.removals.subtract(selection) }.disabled(selection.isEmpty)
                Button("Remove flag") { model.markFine(model.games.filter { selection.contains($0.id) }) }.disabled(selection.isEmpty)
                Spacer()
                Button("Copy selected to library") { model.copyToLibrary(selection) }.disabled(selection.isEmpty)
                Button("Copy all to library") { model.copyToLibrary(nil) }
                Button("Add games to \(system == "All" ? "…" : system)") { model.addFiles(system: system) }.disabled(system == "All" || !model.canAdd)
            }
        }
        .padding()
        .disabled(model.busy || !model.connected)
    }
}

struct ChangesView: View {
    @EnvironmentObject var model: Model
        @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            List {
                Section("To remove (\(model.removals.count))") {
                    ForEach(model.games.filter { model.removals.contains($0.id) }) { g in
                        HStack { Text("\(g.system) · \(g.name)"); Spacer(); Button("Keep") { model.removals.remove(g.id) } }
                    }
                }
                Section("To add (\(model.additions.count))") {
                    ForEach(model.additions) { a in
                        HStack { Text("\(a.system) · \(a.name)"); Spacer(); Button("Cancel") { model.additions.removeAll { $0.id == a.id } } }
                    }
                }
            }
            if model.layout == .easyroms {
                Text("On this device removing a game takes its file off the card. A copy is kept in your library.")
            } else {
                Toggle("Also take the removed games' files off the card (a copy is kept in your library)", isOn: $model.removeFiles)
            }
            Button("Save changes…") { confirm = true }.disabled(model.pending == 0 || model.busy)
        }
        .padding()
        .confirmationDialog("Save \(model.removals.count) removals and \(model.additions.count) additions?", isPresented: $confirm) {
            Button("Back up and save") { model.apply(removeFiles: model.removeFiles) }
        }
    }
}

struct BackupsView: View {
    @EnvironmentObject var model: Model
    @State private var chosen: URL?
    @State private var chosenCard: URL?
    @State private var chosenConsole: URL?
    @State private var chosenFirmware: URL?
    @State private var confirmFirmware = false
    @State private var doomed: [URL] = []

    private func delete(_ url: URL) -> some View {
        Button { doomed = [url] } label: { Image(systemName: "trash") }
            .help("Delete this backup").disabled(model.busy)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Back up game list now") { model.backUpCatalogue() }.disabled(!model.connected || model.layout?.listFile == nil || model.has("Backups"))
                Button("Back up whole card") { model.backUpCard() }.disabled(!model.isCard || model.has("Card backups"))
                Button("Back up console") { model.backUpConsole() }.disabled(!model.adbReady || !model.isAndroid || model.has("Console backups"))
                Button("Back up firmware…") { confirmFirmware = true }
                    .disabled(!model.isAndroid || model.has("Firmware backups"))
                Button("Show in Finder") { NSWorkspace.shared.open(model.library) }
                Button("Keep only originals (\(model.unneededBackups.count))") { doomed = model.unneededBackups }
                    .help("Remove failed attempts and extra copies").disabled(model.unneededBackups.isEmpty)
            }
            .disabled(model.busy)
            if !model.connected { Text("Open the card or console on the Console page to back up or restore.").foregroundStyle(.orange) }
            List {
                Section("Firmware (the console's whole internal memory)") {
                    if model.firmwareBackups.isEmpty { Text("None yet. Make one before changing anything inside the console.").foregroundStyle(.secondary) }
                    ForEach(model.firmwareBackups, id: \.self) { url in
                        HStack {
                            Text(url.lastPathComponent)
                            if !Firmware.complete(url) { Text("not finished").foregroundStyle(.orange) }
                            Spacer()
                            Button("Restore firmware…") { chosenFirmware = url }.disabled(!Firmware.complete(url) || !model.fits(url) || model.busy)
                            delete(url)
                        }
                    }
                    Button("Copy firmware log") { model.copyFirmwareLog() }.disabled(model.firmwareBackups.isEmpty)
                }
                Section("Game list backups") {
                    if model.backups.isEmpty { Text("None yet. One is made as soon as you open the card.").foregroundStyle(.secondary) }
                    ForEach(model.backups, id: \.self) { url in
                        HStack {
                            Text(url.deletingPathExtension().lastPathComponent)
                            Spacer()
                            Button("Restore…") { chosen = url }.disabled(!model.connected || !model.fits(url) || model.busy)
                            delete(url)
                        }
                    }
                }
                Section("Console backups (emulator cores, internal files and apps)") {
                    if model.consoleBackups.isEmpty { Text("None yet. Connect the console by cable and press Back up console.").foregroundStyle(.secondary) }
                    ForEach(model.consoleBackups, id: \.self) { url in
                        HStack {
                            Text(url.lastPathComponent)
                            Spacer()
                            Button("Copy back…") { chosenConsole = url }.disabled(!model.adbReady || !model.fits(url) || model.busy)
                            delete(url)
                        }
                    }
                }
                Section("Whole card backups") {
                    if model.hasUnfinishedBackup && !model.busy {
                        HStack {
                            Text("A backup didn't finish and can't be used yet.").foregroundStyle(.orange)
                            Spacer()
                            Button("Continue it") { model.backUpCard() }.disabled(!model.isCard)
                        }
                    }
                    if model.cardBackups.isEmpty { Text("None yet. This is the complete undo for the card.").foregroundStyle(.secondary) }
                    ForEach(model.cardBackups, id: \.self) { url in
                        HStack {
                            Text(url.lastPathComponent)
                            Spacer()
                            Button("Put back…") { chosenCard = url }.disabled(!model.isCard || !model.fits(url) || model.busy)
                            delete(url)
                        }
                    }
                }
            }
        }
        .padding()
        .confirmationDialog(doomed.count == 1 ? "Delete this backup?" : "Delete \(doomed.count) extra and failed backups?",
                            isPresented: Binding(get: { !doomed.isEmpty }, set: { if !$0 { doomed = [] } })) {
            Button("Move to Trash", role: .destructive) { model.trash(doomed) }
        } message: {
            Text("\(doomed.map { $0.deletingLastPathComponent().lastPathComponent + ": " + $0.lastPathComponent }.joined(separator: "\n"))\n\nYou can get it back from the Trash. The disk space is freed when you empty the Trash.")
        }
        .confirmationDialog("Back up the console's firmware?", isPresented: $confirmFirmware) {
            Button("Start") { model.backUpFirmware() }
        } message: {
            Text("This only reads from the console. The first time, it downloads the mtkclient tool and a copy of Python. When asked, switch the console off, unplug it, then plug it in. It can take a long while and needs several gigabytes free.")
        }
        .confirmationDialog("Write this firmware back to the console?", isPresented: Binding(get: { chosenFirmware != nil }, set: { if !$0 { chosenFirmware = nil } }), presenting: chosenFirmware) { url in
            Button("Overwrite the console's memory", role: .destructive) { model.restoreFirmware(url) }
        } message: { _ in
            Text("Only for a console that no longer starts properly. This overwrites Android, its apps, settings and internal files with the backup's, and takes a long while. An interrupted write can leave the console unusable until it is restored again.")
        }
        .confirmationDialog("Restore this game list?", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), presenting: chosen) { url in
            Button("Restore") { model.restore(url) }
        }
        .confirmationDialog("Copy these files back to the console?", isPresented: Binding(get: { chosenConsole != nil }, set: { if !$0 { chosenConsole = nil } }), presenting: chosenConsole) { url in
            Button("Copy back") { model.restoreConsole(url) }
        } message: { _ in
            Text("Files on the console's storage are overwritten with the backup's copies. Nothing is deleted, and the apps are not reinstalled.")
        }
        .confirmationDialog("Put the card back to this backup?", isPresented: Binding(get: { chosenCard != nil }, set: { if !$0 { chosenCard = nil } }), presenting: chosenCard) { url in
            Button("Put back") { model.putBack(url) }
        } message: { _ in
            Text("Missing and changed files are copied back from the backup, including the game list. Nothing on the card is deleted.")
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var updater: Updater

    var body: some View {
        Form {
            Section("Library") {
                Text(model.library.path).textSelection(.enabled)
                Button("Move library…") { model.moveLibrary() }.disabled(model.busy)
                Button("Show in Finder") { NSWorkspace.shared.open(model.library) }
            }
            Section("App") {
                Text("Version \(updater.current)")
                Button("Check for updates") { Task { await updater.check(manual: true) } }
                Button("Copy activity log (paste it to Claude)") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.log.joined(separator: "\n"), forType: .string)
                }
                Button("Copy last crash report (paste it to Claude)") { CrashReports.copyLatest() }.disabled(CrashReports.latest() == nil)
            }
        }
        .formStyle(.grouped)
    }
}
