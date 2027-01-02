import SwiftUI

/// The card's other files (BIOS, emulator support, themes, pictures) and the console's own storage.
enum Support {
    struct Item: Identifiable, Hashable {
        let name: String
        let isFolder: Bool
        let size: Int
        var id: String { name }
    }

    private static var fm: FileManager { .default }

    static func join(_ folder: String, _ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }

    /// What's in a folder of the card. At the top only folders are shown, and games are left to the Games page.
    static func list(_ card: URL, _ folder: String, games: Set<String> = ["roms"]) -> [Item] {
        let dir = folder.isEmpty ? card : card.appendingPathComponent(folder)
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.compactMap { name -> Item? in
            if name.hasPrefix(".") || name == "LOST.DIR" || name == "System Volume Information" { return nil }
            var isDir: ObjCBool = false
            let path = dir.appendingPathComponent(name).path
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return nil }
            if folder.isEmpty && (!isDir.boolValue || games.contains(name)) { return nil }
            return Item(name: name, isFolder: isDir.boolValue, size: isDir.boolValue ? 0 : Vault.size(URL(fileURLWithPath: path)) ?? 0)
        }.sorted { ($0.isFolder ? 0 : 1, $0.name.lowercased()) < ($1.isFolder ? 0 : 1, $1.name.lowercased()) }
    }

    /// Copies a file, or a folder with everything in it.
    static func copyTree(_ from: URL, _ to: URL) throws {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: from.path, isDirectory: &isDir) else { throw ArcadeError("\(from.lastPathComponent) isn't there any more.") }
        if isDir.boolValue {
            try fm.createDirectory(at: to, withIntermediateDirectories: true)
            for name in try fm.contentsOfDirectory(atPath: from.path) {
                try copyTree(from.appendingPathComponent(name), to.appendingPathComponent(name))
            }
        } else {
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Files.copy(from, to)
        }
    }

    /// Adds files to a card folder. A file that gets replaced is first kept under `keep`.
    static func add(_ files: [URL], to folder: String, card: URL, keep: URL) throws {
        for file in files {
            let rel = join(folder, file.lastPathComponent)
            let to = card.appendingPathComponent(rel), temp = to.appendingPathExtension("new")
            if fm.fileExists(atPath: to.path) { try copyTree(to, keep.appendingPathComponent(rel)) }
            try copyTree(file, temp)
            if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
            try fm.moveItem(at: temp, to: to)
        }
    }

    /// Takes something off the card, after keeping a copy under `keep`.
    static func remove(_ rel: String, card: URL, keep: URL) throws {
        let from = card.appendingPathComponent(rel)
        try copyTree(from, keep.appendingPathComponent(rel))
        try fm.removeItem(at: from)
    }

    // MARK: The console's internal storage (emulator cores, their settings and saves) and its two apps

    static let internalStorage = "/storage/sdcard0/"

    static func backUpConsole(_ store: AdbStore, to folder: URL) throws {
        let partial = folder.appendingPathExtension("unfinished")
        let files = partial.appendingPathComponent("storage"), apps = partial.appendingPathComponent("apps")
        try fm.createDirectory(at: apps, withIntermediateDirectories: true)
        _ = try store.adb.run(["-s", store.serial, "pull", internalStorage, files.path])
        guard try !Vault.files(in: files).isEmpty else { throw ArcadeError("The console didn't send any files.") }
        for app in ["com.xugame.gameconsole", ADB.menuApp] {
            for line in try store.sh("pm path \(app)").split(whereSeparator: \.isNewline) where line.hasPrefix("package:") {
                let remote = String(line.dropFirst("package:".count)).trimmingCharacters(in: .whitespaces)
                _ = try store.adb.run(["-s", store.serial, "pull", remote, apps.appendingPathComponent(app + ".apk").path])
            }
        }
        try fm.moveItem(at: partial, to: folder)
    }

    /// Copies a console backup's files back. Nothing is deleted, and the apps are left as they are.
    static func restoreConsole(_ store: AdbStore, from folder: URL, progress: (Int, Int) -> Void) throws -> Int {
        let root = folder.appendingPathComponent("storage")
        let list = try Vault.files(in: root)
        for (i, rel) in list.enumerated() {
            let dest = internalStorage + rel
            _ = try store.sh("mkdir -p \(AdbStore.quote((dest as NSString).deletingLastPathComponent))")
            _ = try store.adb.run(["-s", store.serial, "push", root.appendingPathComponent(rel).path, dest])
            progress(i + 1, list.count)
        }
        return list.count
    }
}

struct SupportView: View {
    @EnvironmentObject var model: Model
    @State private var folder = ""
    @State private var selection: String?
    @State private var confirmRemove = false

    var body: some View {
        let items = model.supportItems(folder)
        let chosen = items.first { $0.id == selection }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Up") { folder = (folder as NSString).deletingLastPathComponent; selection = nil }.disabled(folder.isEmpty)
                Text(folder.isEmpty ? "Card" : folder).textSelection(.enabled)
                Spacer()
            }
            if !model.isCard { Text("Put the card in your Mac and open it to manage BIOS, emulator, theme and picture files.").foregroundStyle(.orange) }
            List(items, selection: $selection) { item in
                HStack {
                    Image(systemName: item.isFolder ? "folder" : "doc")
                    Text(item.name)
                    Spacer()
                    if !item.isFolder { Text(ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file)).foregroundStyle(.secondary) }
                    if item.isFolder { Button("Open") { folder = Support.join(folder, item.name); selection = nil } }
                }
                .tag(item.id)
            }
            HStack {
                Button("Add or replace files…") { model.addSupportFiles(folder) }.disabled(folder.isEmpty)
                Button("Copy to library") { if let c = chosen { model.copySupport(Support.join(folder, c.name)) } }.disabled(chosen == nil)
                Spacer()
                Button("Remove…", role: .destructive) { confirmRemove = true }.disabled(chosen == nil)
            }
        }
        .padding()
        .disabled(model.busy || !model.isCard)
        .confirmationDialog("Remove \(selection ?? "") from the card?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { if let s = selection { model.removeSupport(Support.join(folder, s)); selection = nil } }
        } message: {
            Text("A copy is kept in your library, under Removed. Emulators may stop working without their support files.")
        }
    }
}
