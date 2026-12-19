import AppKit
import Foundation

@MainActor
final class AppModel: ObservableObject {
    private let d = UserDefaults.standard
    @Published var server: String { didSet { d.set(server, forKey: "server") } }
    @Published var email: String { didSet { d.set(email, forKey: "email") } }
    @Published var token: String?
    @Published var playlists: [Playlist] = []
    @Published var selected: Set<String> { didSet { d.set(Array(selected), forKey: "selected") } }
    @Published var volumes: [URL] = []
    @Published var dest: URL? { didSet { d.set(dest?.path, forKey: "dest") } }
    @Published var message = ""
    @Published var busy = false
    @Published var options = SyncOptions()
    let syncer = Syncer()
    let updater = Updater()

    init() {
        server = d.string(forKey: "server") ?? ""
        email = d.string(forKey: "email") ?? ""
        selected = Set(d.stringArray(forKey: "selected") ?? [])
        token = Keychain.get("token")
        if let p = d.string(forKey: "dest") { dest = URL(fileURLWithPath: p) }
        refreshVolumes()
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshVolumes() }
            }
        }
        if token != nil { Task { await loadPlaylists() } }
    }

    var signedIn: Bool { token != nil }

    func refreshVolumes() {
        let keys: [URLResourceKey] = [.volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey, .volumeNameKey]
        let all = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        volumes = all.filter {
            let v = try? $0.resourceValues(forKeys: Set(keys))
            return ($0.path != "/") && (v?.volumeIsRemovable == true || (v?.volumeIsEjectable == true && v?.volumeIsInternal != true))
        }
        // A card that was chosen but has been pulled out is forgotten.
        if let dest, !FileManager.default.fileExists(atPath: dest.path) { self.dest = nil }
        if dest == nil, volumes.count == 1 { dest = volumes[0] }
    }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.directoryURL = URL(fileURLWithPath: "/Volumes")
        p.prompt = "Use this folder"
        if p.runModal() == .OK { dest = p.url }
    }

    func signIn(password: String) async {
        busy = true; message = ""
        defer { busy = false }
        do {
            let t = try await JamzAPI.login(server: server, email: email.trimmingCharacters(in: .whitespaces).lowercased(), password: password)
            Keychain.set(t, for: "token"); token = t
            await loadPlaylists()
        } catch { message = error.localizedDescription }
    }

    func signOut() { Keychain.delete("token"); token = nil; playlists = [] }

    func loadPlaylists() async {
        guard let token else { return }
        busy = true; defer { busy = false }
        do {
            playlists = try await JamzAPI(server: server, token: token).playlists()
            selected = selected.intersection(Set(playlists.map(\.id)))
            message = ""
        } catch APIError.signedOut { signOut(); message = APIError.signedOut.localizedDescription }
        catch { message = error.localizedDescription }
    }

    func startSync() {
        guard let token, let dest else { return }
        let chosen = playlists.filter { selected.contains($0.id) }
        guard !chosen.isEmpty, let api = try? JamzAPI(server: server, token: token) else { return }
        let opts = options
        Task { await syncer.run(api: api, playlists: chosen, dest: dest, options: opts) }
    }
}
