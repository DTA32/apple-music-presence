import AMPCore
import Foundation
@testable import LastFM
import Testing

/// Talks to a real dta32-site-backend. Opt-in, and only ever point it at a local/test server:
///   AMP_LIVE_MUSIC_DIARY=http://localhost:18093 AMP_LIVE_MUSIC_DIARY_TOKEN=… swift test --filter Live
@Suite(.enabled(if: ProcessInfo.processInfo.environment["AMP_LIVE_MUSIC_DIARY"] != nil))
struct LiveMusicDiaryTests {
    let client: MusicDiaryClient = {
        let env = ProcessInfo.processInfo.environment
        return MusicDiaryClient(
            baseURL: MusicDiaryClient.normalizedBaseURL(env["AMP_LIVE_MUSIC_DIARY"] ?? "")!,
            token: env["AMP_LIVE_MUSIC_DIARY_TOKEN"] ?? ""
        )
    }()

    @Test func roundTrip() async throws {
        try await client.checkToken()
        let track = Track(persistentID: "0123456789ABCDEF", title: "AMP Live Test Song", artist: "AMP Live Test Artist", album: "AMP Live Album", duration: 180)
        try await client.nowPlaying(track, position: 30)
        let scrobble = Scrobble(track: track, timestamp: Date().addingTimeInterval(-120))
        #expect(try await client.scrobble([scrobble]).map(\.isAccepted) == [true])
        // A retry after a lost response is a duplicate on the server, which still counts as delivered.
        #expect(try await client.scrobble([scrobble]).map(\.isAccepted) == [true])
        try await client.clearNowPlaying()
    }
}
