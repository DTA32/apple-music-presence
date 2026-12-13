import AMPCore
import Foundation

/// Where scrobbles go. Exactly one sink is active at a time (Settings › Scrobbling › "Scrobble to"):
/// Last.fm directly, or a music-diary server (dta32-site-backend), which forwards to Last.fm itself.
/// Sending to both would scrobble every play twice.
public protocol ScrobbleSink: Sendable {
    /// `position` is the playhead in seconds, so a server can show progress. Last.fm ignores it.
    func nowPlaying(_ track: Track, position: TimeInterval?) async throws
    /// Playback paused or stopped. A no-op where the service has no such call (Last.fm).
    func clearNowPlaying() async throws
    /// Up to 50 scrobbles. Returns one outcome per input, in order.
    func scrobble(_ batch: [Scrobble]) async throws -> [ScrobbleOutcome]
}

/// How the submitter reacts to a sink's error.
public protocol ScrobbleSinkError: Error, CustomStringConvertible {
    /// Temporary: keep the queue and retry with backoff.
    var isRetryable: Bool { get }
    /// Credentials rejected: keep the queue and stop until the user reconnects.
    var isInvalidSession: Bool { get }
}

extension LastFMError: ScrobbleSinkError {}

/// Last.fm directly, with the user's session key.
public struct LastFMSink: ScrobbleSink {
    let client: LastFMClient
    let sessionKey: String
    let sendAlbumArtist: Bool

    public init(client: LastFMClient, sessionKey: String, sendAlbumArtist: Bool) {
        self.client = client
        self.sessionKey = sessionKey
        self.sendAlbumArtist = sendAlbumArtist
    }

    public func nowPlaying(_ track: Track, position: TimeInterval?) async throws {
        try await client.updateNowPlaying(track, sessionKey: sessionKey, sendAlbumArtist: sendAlbumArtist)
    }

    public func clearNowPlaying() async throws {}

    public func scrobble(_ batch: [Scrobble]) async throws -> [ScrobbleOutcome] {
        try await client.scrobble(batch, sessionKey: sessionKey, sendAlbumArtist: sendAlbumArtist)
    }
}
