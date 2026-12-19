import AppKit
import Foundation

@MainActor
final class AppModel: ObservableObject {
    private let d = UserDefaults.standard
    @Published var server: String { didSet { d.set(server, forKey: "server") } }
    @Published var email: String { didSet { d.set(email, forKey: "email") } }
    @Published var remember: Bool { didSet { d.set(remember, forKey: "remember"); if !remember { Keychain.delete("password") } } }
    @Published var token: String?
    @Published var playlists: [Playlist] = []
    @Published var selected: Set<String> { didSet { d.set(Array(selected), forKey: "selected") } }
    @Published var volumes: [URL] = []
    @Published var dests: [URL] { didSet { d.set(dests.map(\.path), forKey: "dests") } }   // every card (or folder) to sync to, at the same time
    @Published var message = ""
    @Published var busy = false
    @Published var options = SyncOptions()
    let syncer = Syncer()
    let updater = Updater()

    init() {
        server = d.string(forKey: "server") ?? ""
        email = d.string(forKey: "email") ?? ""
        selected = Set(d.stringArray(forKey: "selected") ?? [])
        remember = d.object(forKey: "remember") as? Bool ?? true
        token = Keychain.get("token")
        dests = (d.stringArray(forKey: "dests") ?? (d.string(forKey: "dest").map { [$0] } ?? [])).map { URL(fileURLWithPath: $0) }
        refreshVolumes()
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshVolumes() }
            }
        }
        if token != nil { Task { await loadPlaylists() } }
        else if remember, Keychain.get("password") != nil { Task { _ = await autoSignIn() } }
    }

    var signedIn: Bool { token != nil }

    func refreshVolumes() {
        let keys: [URLResourceKey] = [.volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey, .volumeNameKey]
        let all = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        volumes = all.filter {
            let v = try? $0.resourceValues(forKeys: Set(keys))
            return ($0.path != "/") && (v?.volumeIsRemovable == true || (v?.volumeIsEjectable == true && v?.volumeIsInternal != true))
        }
        // A card that was chosen but has been pulled out is forgotten; with nothing chosen, every card found is chosen.
        dests = dests.filter { FileManager.default.fileExists(atPath: $0.path) }
        if dests.isEmpty { dests = volumes }
    }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.directoryURL = URL(fileURLWithPath: "/Volumes")
        p.prompt = "Use this folder"
        if p.runModal() == .OK, let u = p.url, !dests.contains(u) { dests.append(u) }
    }

    func signIn(password: String) async {
        busy = true; message = ""
        defer { busy = false }
        do {
            let t = try await JamzAPI.login(server: server, email: email.trimmingCharacters(in: .whitespaces).lowercased(), password: password)
            Keychain.set(t, for: "token"); token = t
            if remember { Keychain.set(password, for: "password") } else { Keychain.delete("password") }
            await loadPlaylists()
        } catch { message = error.localizedDescription }
    }

    /// Signs in again with the password kept in the Keychain (when "Remember my details" is on).
    func autoSignIn() async -> Bool {
        guard remember, let pw = Keychain.get("password"), !server.isEmpty, !email.isEmpty else { return false }
        busy = true; defer { busy = false }
        do {
            let t = try await JamzAPI.login(server: server, email: email.trimmingCharacters(in: .whitespaces).lowercased(), password: pw)
            Keychain.set(t, for: "token"); token = t; message = ""
            return true
        } catch { message = error.localizedDescription; return false }
    }

    /// Signing out on purpose also forgets the saved password.
    func signOut(forget: Bool = true) { Keychain.delete("token"); if forget { Keychain.delete("password") }; token = nil; playlists = [] }

    func loadPlaylists() async {
        guard let token else { return }
        busy = true; defer { busy = false }
        do {
            playlists = try await JamzAPI(server: server, token: token).playlists()
            selected = selected.intersection(Set(playlists.map(\.id)))
            message = ""
        } catch APIError.signedOut {
            // The 90-day sign-in ran out: sign in again by itself when the details are saved.
            signOut(forget: false)
            if await autoSignIn() { await loadPlaylists() } else { message = APIError.signedOut.localizedDescription }
        }
        catch { message = error.localizedDescription }
    }

    func startSync() {
        guard let token, !dests.isEmpty else { return }
        let dests = self.dests
        let chosen = playlists.filter { selected.contains($0.id) }
        guard !chosen.isEmpty, let api = try? JamzAPI(server: server, token: token) else { return }
        let opts = options
        Task { await syncer.run(api: api, playlists: chosen, dests: dests, options: opts) }
    }
}
