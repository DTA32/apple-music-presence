import AMPCore
import Foundation

public enum MusicDiaryError: ScrobbleSinkError, Equatable {
    case notConfigured
    /// 401: wrong or revoked WRITE_TOKEN.
    case unauthorized
    case http(status: Int, message: String)
    case network(String)
    case decoding(String)

    public var isRetryable: Bool {
        switch self {
        case .network: true
        // 503 also covers a server whose WRITE_TOKEN isn't set yet.
        case .http(let status, _): status >= 500 || status == 429
        case .notConfigured, .unauthorized, .decoding: false
        }
    }

    public var isInvalidSession: Bool { self == .unauthorized }

    public var description: String {
        switch self {
        case .notConfigured: "music-diary server URL or token is missing"
        case .unauthorized: "music-diary rejected the token"
        case .http(let status, let message): message.isEmpty ? "HTTP \(status)" : "HTTP \(status): \(message)"
        case .network(let message): message
        case .decoding(let message): "Unexpected response: \(message)"
        }
    }
}

/// dta32-site-backend's music diary (`/v3/music/*`), authenticated with its static WRITE_TOKEN.
/// Responses are `{"data": …, "message": …}`; success or failure is the HTTP status.
public actor MusicDiaryClient: ScrobbleSink {
    public nonisolated let baseURL: URL
    private let token: String
    private let transport: any HTTPTransport

    public init(baseURL: URL, token: String, transport: any HTTPTransport = URLSessionTransport()) {
        self.baseURL = baseURL
        self.token = token
        self.transport = transport
    }

    /// Accepts "https://api.dta32.my.id" or "api.dta32.my.id/" style input; nil if unusable.
    public static func normalizedBaseURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let scheme = url.scheme, ["http", "https"].contains(scheme), url.host() != nil else { return nil }
        return url
    }

    // MARK: - ScrobbleSink

    public func nowPlaying(_ track: Track, position: TimeInterval?) async throws {
        var body = Self.trackFields(track)
        body["started_at"] = Self.timestamp(Date().addingTimeInterval(-max(0, position ?? 0)))
        _ = try await send("POST", "/v3/music/now-playing", body: body)
    }

    public func clearNowPlaying() async throws {
        _ = try await send("DELETE", "/v3/music/now-playing", body: nil)
    }

    public func scrobble(_ batch: [Scrobble]) async throws -> [ScrobbleOutcome] {
        precondition(batch.count <= 50, "music-diary accepts at most 50 scrobbles per request")
        let items: [[String: Any]] = batch.map { scrobble in
            var item = Self.trackFields(scrobble.track)
            item["client_id"] = scrobble.id.uuidString.lowercased()
            item["played_at"] = Self.timestamp(scrobble.timestamp)
            item["apple_id"] = scrobble.track.persistentID
            return item
        }
        let data = try await send("POST", "/v3/music/scrobbles", body: ["scrobbles": items])
        return try Self.parseOutcomes(data, batch: batch)
    }

    /// Checks the URL and token without writing anything.
    public func checkToken() async throws {
        _ = try await send("GET", "/v3/music/token-check", body: nil)
    }

    // MARK: - Plumbing

    static func trackFields(_ track: Track) -> [String: Any] {
        var fields: [String: Any] = ["artist": track.artist, "title": track.title]
        if let album = track.album { fields["album"] = album }
        if let albumArtist = track.albumArtist { fields["album_artist"] = albumArtist }
        if let duration = track.duration, duration > 0 { fields["duration_ms"] = Int((duration * 1000).rounded()) }
        return fields
    }

    static func timestamp(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
    }

    /// `accepted` and `duplicate` both mean the server has the play (a retry after a lost response).
    static func parseOutcomes(_ data: Any?, batch: [Scrobble]) throws -> [ScrobbleOutcome] {
        guard let results = (data as? [String: Any])?["results"] as? [[String: Any]] else {
            throw MusicDiaryError.decoding("missing results")
        }
        var byID: [String: String] = [:]
        for result in results {
            if let id = (result["client_id"] as? String)?.lowercased(), let status = result["status"] as? String { byID[id] = status }
        }
        return try batch.map { scrobble in
            switch byID[scrobble.id.uuidString.lowercased()] {
            case "accepted", "duplicate": ScrobbleOutcome(ignoredCode: 0, ignoredMessage: "")
            case let other?: ScrobbleOutcome(ignoredCode: -1, ignoredMessage: "music-diary: \(other)")
            case nil: throw MusicDiaryError.decoding("no result for \(scrobble.id)")
            }
        }
    }

    /// Returns the envelope's `data`.
    func send(_ method: String, _ path: String, body: [String: Any]?) async throws -> Any? {
        guard !token.isEmpty else { throw MusicDiaryError.notConfigured }
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("AppleMusicPresence/1.0", forHTTPHeaderField: "User-Agent")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            throw MusicDiaryError.network(error.localizedDescription)
        }
        let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let message = envelope?["message"] as? String ?? ""
        if response.statusCode == 401 { throw MusicDiaryError.unauthorized }
        guard (200..<300).contains(response.statusCode) else {
            throw MusicDiaryError.http(status: response.statusCode, message: message)
        }
        return envelope?["data"]
    }
}
