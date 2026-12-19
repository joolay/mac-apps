import Foundation

struct Playlist: Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let total: Int?
    let n_saved: Int?   // songs of this playlist that exist as music files on the Umbrel
    let n_songs: Int?
}

struct Track: Decodable {
    let id: String
    let title: String?
    let artist: String?
    let album: String?
    let duration_ms: Int?
}

struct SavedFile: Decodable {
    let path: String        // relative to the Music folder on the Umbrel
    let track_id: String?
    let format: String?
    let size: Int?
}

enum APIError: LocalizedError {
    case badServer
    case signedOut
    case server(Int, String)

    var errorDescription: String? {
        switch self {
        case .badServer: return "That server address doesn't look right."
        case .signedOut: return "Your sign-in has expired. Please sign in again."
        case .server(let code, let msg): return msg.isEmpty ? "The server answered \(code)." : msg
        }
    }
}

/// The Umbrel's own "save as music files" job (one at a time).
struct SaveJob: Decodable {
    let running: Bool
    let done: Int?
    let total: Int?
    let errors: Int?
    let label: String?
    let message: String?
}

/// Talks to the JoolzJamz app on the Umbrel (the same routes its web page uses).
struct JamzAPI {
    let base: URL
    var token: String = ""

    init(server: String, token: String = "") throws {
        var s = server.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { throw APIError.badServer }
        if !s.lowercased().hasPrefix("http") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        guard let u = URL(string: s), u.host != nil else { throw APIError.badServer }
        self.base = u
        self.token = token
    }

    private func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil) throws -> URLRequest {
        guard var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false) else { throw APIError.badServer }
        if !query.isEmpty { c.queryItems = query }
        guard let url = c.url else { throw APIError.badServer }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.timeoutInterval = 60
        if !token.isEmpty { r.setValue(token, forHTTPHeaderField: "x-gd-token") }
        if let body { r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "content-type") }
        return r
    }

    private func check(_ data: Data?, _ resp: URLResponse) throws {
        guard let h = resp as? HTTPURLResponse else { return }
        if h.statusCode == 401 { throw APIError.signedOut }
        if h.statusCode >= 400 {
            var msg = ""
            if let data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { msg = j["message"] as? String ?? "" }
            throw APIError.server(h.statusCode, msg)
        }
    }

    private func getJSON<T: Decodable>(_ path: String, query: [URLQueryItem] = [], as: T.Type) async throws -> T {
        let (data, resp) = try await URLSession.shared.data(for: request(path, query: query))
        try check(data, resp)
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Signs in with the JoolzApp account; returns the session token (valid 90 days).
    static func login(server: String, email: String, password: String) async throws -> String {
        let api = try JamzAPI(server: server)
        let body = try JSONSerialization.data(withJSONObject: ["email": email, "password": password, "remember": true])
        let (data, resp) = try await URLSession.shared.data(for: api.request("api/account/login", method: "POST", body: body))
        if let h = resp as? HTTPURLResponse, h.statusCode == 401 { throw APIError.server(401, "That email and password don't match.") }
        try api.check(data, resp)
        struct R: Decodable { let token: String }
        return try JSONDecoder().decode(R.self, from: data).token
    }

    func playlists() async throws -> [Playlist] {
        struct R: Decodable { let playlists: [Playlist] }
        return try await getJSON("api/state", as: R.self).playlists
    }

    func tracks(of playlist: String) async throws -> [Track] {
        struct R: Decodable { let tracks: [Track] }
        return try await getJSON("api/tracks", query: [URLQueryItem(name: "playlist", value: playlist)], as: R.self).tracks
    }

    func saveJob() async throws -> SaveJob {
        struct R: Decodable { let dl: SaveJob }
        return try await getJSON("api/state", as: R.self).dl
    }

    /// Asks the Umbrel to save every song of a playlist as music files (songs already saved are skipped).
    func startSave(playlist: String, format: String, rate: Int) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["kind": "playlist", "id": playlist, "format": format, "rate": rate, "dest": "umbrel"])
        let (data, resp) = try await URLSession.shared.data(for: request("api/save", method: "POST", body: body))
        try check(data, resp)
    }

    func cancelSave() async {
        if let (d, r) = try? await URLSession.shared.data(for: request("api/save/cancel", method: "POST", body: Data("{}".utf8))) { try? check(d, r) }
    }

    func savedFiles() async throws -> [SavedFile] {
        struct R: Decodable { let saved: [SavedFile] }
        return try await getJSON("api/saved", as: R.self).saved
    }

    /// Downloads one music file from the Umbrel to a temporary file.
    func download(path: String) async throws -> URL {
        let (tmp, resp) = try await URLSession.shared.download(for: request("api/library/file", query: [URLQueryItem(name: "path", value: path), URLQueryItem(name: "dl", value: "1")]))
        try check(nil, resp)
        return tmp
    }
}
