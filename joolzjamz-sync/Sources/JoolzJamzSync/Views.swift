import SwiftUI

@main
struct JoolzJamzSyncApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        WindowGroup("JoolzJamz Sync") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 560, minHeight: 640)
                .onAppear { NSApplication.shared.setActivationPolicy(.regular); NSApplication.shared.activate(ignoringOtherApps: true) }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 0) {
            if model.signedIn { SyncView() } else { LoginView() }
            UpdateFooter(updater: model.updater)
        }
        .onAppear { model.updater.start { model.syncer.running } }
    }
}

struct UpdateFooter: View {
    @ObservedObject var updater: Updater
    var body: some View {
        HStack(spacing: 8) {
            Text("Version \(updater.current)")
            if !updater.status.isEmpty { Text("· " + updater.status).lineLimit(1) }
            Spacer()
            Button("Check for updates") { Task { await updater.check(manual: true) } }.buttonStyle(.link).disabled(updater.busy)
        }
        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.vertical, 6)
    }
}

struct LoginView: View {
    @EnvironmentObject var model: AppModel
    @State private var password = ""
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "music.note.list").font(.system(size: 44)).foregroundStyle(.tint)
            Text("JoolzJamz Sync").font(.largeTitle.bold())
            Text("Sign in with your JoolzApp account (admin).").foregroundStyle(.secondary)
            VStack(spacing: 10) {
                TextField("JoolzJamz address, e.g. https://joolzjamz.macaw-chroma.ts.net", text: $model.server).textFieldStyle(.roundedBorder)
                TextField("Email", text: $model.email).textFieldStyle(.roundedBorder)
                SecureField("Password", text: $password).textFieldStyle(.roundedBorder).onSubmit(go)
            }.frame(maxWidth: 380)
            Toggle("Remember my details (kept in the Mac's Keychain)", isOn: $model.remember).toggleStyle(.checkbox).font(.callout)
            if !model.message.isEmpty { Text(model.message).foregroundStyle(.red).multilineTextAlignment(.center).textSelection(.enabled).frame(maxWidth: 460) }
            Button(action: go) { if model.busy { ProgressView().controlSize(.small) } else { Text("Sign in") } }
                .keyboardShortcut(.defaultAction).disabled(model.busy || model.server.isEmpty || model.email.isEmpty || password.isEmpty)
        }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func go() { let p = password; password = ""; Task { await model.signIn(password: p) } }
}

struct SyncView: View {
    @EnvironmentObject var model: AppModel
    var body: some View { Inner(syncer: model.syncer) }

    struct Inner: View {
        @EnvironmentObject var model: AppModel
        @ObservedObject var syncer: Syncer
        private var cardList: [URL] { model.volumes + model.dests.filter { !model.volumes.contains($0) } }
        private func free(_ u: URL) -> String { Syncer.freeSpace(u).map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) + " free" } ?? "" }
        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Playlists").font(.title2.bold())
                    Spacer()
                    Button("Refresh") { Task { await model.loadPlaylists() } }.disabled(model.busy || syncer.running)
                    Button("Sign out") { model.signOut() }.disabled(syncer.running)
                }
                if !model.message.isEmpty { Text(model.message).foregroundStyle(.red) }

                HStack {
                    Button("Select all") { model.selected = Set(model.playlists.map(\.id)) }
                    Button("None") { model.selected = [] }
                    Spacer()
                    Text("\(model.selected.count) of \(model.playlists.count) chosen").foregroundStyle(.secondary)
                }.font(.callout)

                List(model.playlists) { p in
                    Toggle(isOn: Binding(get: { model.selected.contains(p.id) }, set: { on in if on { model.selected.insert(p.id) } else { model.selected.remove(p.id) } })) {
                        HStack {
                            Text(p.name)
                            Spacer()
                            if let s = p.n_saved, let n = p.n_songs {
                                Text("\(s)/\(n) on Umbrel").font(.caption).foregroundStyle(s == n ? Color.green : Color.orange)
                            }
                        }
                    }
                }.frame(minHeight: 180)

                GroupBox("SD cards (synced at the same time)") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(cardList, id: \.self) { url in
                            HStack {
                                Toggle(isOn: Binding(get: { model.dests.contains(url) }, set: { on in if on { if !model.dests.contains(url) { model.dests.append(url) } } else { model.dests.removeAll { $0 == url } } })) {
                                    Text(url.lastPathComponent)
                                }
                                Spacer()
                                Text(free(url)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if cardList.isEmpty { Text("No SD card found. Put the cards in and they appear here.").font(.caption).foregroundStyle(.secondary) }
                        HStack {
                            Button("Add other folder…") { model.chooseFolder() }
                            Button { model.refreshVolumes() } label: { Image(systemName: "arrow.clockwise") }.help("Look for cards again")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }

                DisclosureGroup("Options") {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Save missing songs on the Umbrel first, then copy them", isOn: $model.options.downloadMissing)
                        Picker("Quality of newly saved songs (mp3)", selection: $model.options.bitrate) {
                            ForEach([128, 192, 256, 320], id: \.self) { Text("\($0) kbps").tag($0) }
                        }.disabled(!model.options.downloadMissing)
                        Toggle("Number songs in playlist order (001 - …)", isOn: $model.options.numberFiles)
                        Toggle("Write a .m3u8 playlist file in each folder", isOn: $model.options.writeM3U)
                        Toggle("Prefer mp3 when a song is saved in two formats", isOn: $model.options.preferMP3)
                        Toggle("Remove songs from a playlist folder when they leave the playlist", isOn: $model.options.removeStale)
                        Toggle("Eject the card when done", isOn: $model.options.ejectWhenDone)
                    }.padding(.top, 4)
                }

                HStack {
                    Button(syncer.running ? "Stop" : "Sync to card") { syncer.running ? syncer.cancel() : model.startSync() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(!syncer.running && (model.selected.isEmpty || model.dests.isEmpty))
                    if syncer.running { ProgressView(value: syncer.progress).frame(maxWidth: .infinity) }
                }
                if !syncer.status.isEmpty { Text(syncer.status).font(.callout).lineLimit(2) }
                if !syncer.log.isEmpty {
                    ScrollView { VStack(alignment: .leading) { ForEach(Array(syncer.log.enumerated()), id: \.offset) { Text($0.element).font(.caption).frame(maxWidth: .infinity, alignment: .leading) } } }
                        .frame(maxHeight: 110).padding(6).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                }
            }.padding(20)
        }
    }
}
