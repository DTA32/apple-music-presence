import AMPCore
import Foundation
@testable import LastFM
import Testing

@Suite struct MusicDiaryClientTests {
    let base = URL(string: "https://api.example.test")!

    func json(_ request: URLRequest) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
    }

    @Test func scrobbleRequestShapeAndOutcomes() async throws {
        let a = Scrobble(track: sampleTrack, timestamp: Date(timeIntervalSince1970: 1_700_000_000.25))
        let b = Scrobble(track: sampleTrack, timestamp: Date(timeIntervalSince1970: 1_700_000_300))
        // The server answers with lowercase ids; "duplicate" means it already has the play.
        let response = """
        {"data":{"results":[{"client_id":"\(a.id.uuidString.lowercased())","status":"accepted"},
                            {"client_id":"\(b.id.uuidString.lowercased())","status":"duplicate"}]},"message":null}
        """
        let transport = FakeTransport([.success((200, response))])
        let client = MusicDiaryClient(baseURL: base, token: "tok", transport: transport)
        let outcomes = try await client.scrobble([a, b])
        #expect(outcomes.map(\.isAccepted) == [true, true])

        let request = transport.requests[0]
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.example.test/v3/music/scrobbles")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        let items = json(request)["scrobbles"] as? [[String: Any]] ?? []
        #expect(items.count == 2)
        #expect(items[0]["client_id"] as? String == a.id.uuidString.lowercased())
        #expect(items[0]["played_at"] as? String == "2023-11-14T22:13:20.250Z")
        #expect(items[0]["title"] as? String == "Song & Dance")
        #expect(items[0]["album_artist"] as? String == "Various")
        #expect(items[0]["duration_ms"] as? Int == 201_600)
        #expect(items[0]["apple_id"] as? String == "A")
    }

    @Test func errorsAreClassified() async {
        let cases: [(Int, String, MusicDiaryError)] = [
            (401, #"{"data":null,"message":"invalid token"}"#, .unauthorized),
            (503, #"{"data":null,"message":"writes disabled: WRITE_TOKEN not set"}"#, .http(status: 503, message: "writes disabled: WRITE_TOKEN not set")),
            (400, #"{"data":null,"message":"scrobbles[0]: client_id must be a UUID"}"#, .http(status: 400, message: "scrobbles[0]: client_id must be a UUID")),
        ]
        for (status, body, expected) in cases {
            let client = MusicDiaryClient(baseURL: base, token: "tok", transport: FakeTransport([.success((status, body))]))
            await #expect(throws: expected) { try await client.checkToken() }
        }
        #expect(MusicDiaryError.unauthorized.isInvalidSession)
        #expect(MusicDiaryError.http(status: 503, message: "").isRetryable)
        #expect(MusicDiaryError.http(status: 429, message: "").isRetryable)
        #expect(!MusicDiaryError.http(status: 400, message: "").isRetryable)
        #expect(MusicDiaryError.network("offline").isRetryable)
    }

    @Test func nowPlayingAndClear() async throws {
        let transport = FakeTransport([.success((204, "")), .success((204, ""))])
        let client = MusicDiaryClient(baseURL: base, token: "tok", transport: transport)
        let before = Date()
        try await client.nowPlaying(sampleTrack, position: 60)
        try await client.clearNowPlaying()

        let body = json(transport.requests[0])
        #expect(transport.requests[0].url?.path() == "/v3/music/now-playing")
        #expect(body["artist"] as? String == "Artíst")
        let started = try Date(body["started_at"] as? String ?? "", strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true))
        #expect(abs(started.timeIntervalSince(before) + 60) < 2) // playhead 60 s in → started a minute ago
        #expect(transport.requests[1].httpMethod == "DELETE")
    }

    @Test func missingTokenFailsFast() async {
        let transport = FakeTransport([])
        let client = MusicDiaryClient(baseURL: base, token: "", transport: transport)
        await #expect(throws: MusicDiaryError.notConfigured) { try await client.checkToken() }
        #expect(transport.requests.isEmpty)
    }

    @Test func baseURLNormalization() {
        #expect(MusicDiaryClient.normalizedBaseURL(" api.dta32.my.id/ ")?.absoluteString == "https://api.dta32.my.id")
        #expect(MusicDiaryClient.normalizedBaseURL("http://localhost:18093")?.absoluteString == "http://localhost:18093")
        #expect(MusicDiaryClient.normalizedBaseURL("") == nil)
        #expect(MusicDiaryClient.normalizedBaseURL("ftp://x") == nil)
    }

    @Test func revokedTokenStopsSubmitterAndKeepsQueue() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("amp-tests-\(UUID().uuidString)")
        let transport = FakeTransport([.success((401, #"{"data":null,"message":"invalid token"}"#))])
        let queue = ScrobbleQueue(fileURL: dir.appendingPathComponent("queue.json"))
        let submitter = ScrobbleSubmitter(queue: queue, history: ScrobbleHistory(fileURL: dir.appendingPathComponent("history.json")))
        await submitter.configure(sink: MusicDiaryClient(baseURL: base, token: "bad", transport: transport), id: "diary")
        await submitter.enqueue(Scrobble(track: sampleTrack, timestamp: Date()))
        #expect(await queue.count == 1)
        #expect(transport.requests.count == 1)
    }

    @Test func switchingDestinationSendsTheQueueToTheNewSink() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("amp-tests-\(UUID().uuidString)")
        let queue = ScrobbleQueue(fileURL: dir.appendingPathComponent("queue.json"))
        let history = ScrobbleHistory(fileURL: dir.appendingPathComponent("history.json"))
        let submitter = ScrobbleSubmitter(queue: queue, history: history)
        // Queued while not connected anywhere.
        let scrobble = Scrobble(track: sampleTrack, timestamp: Date())
        try await queue.enqueue(scrobble)

        let ok = #"{"data":{"results":[{"client_id":"\#(scrobble.id.uuidString.lowercased())","status":"accepted"}]},"message":null}"#
        let transport = FakeTransport([.success((200, ok))])
        await submitter.configure(sink: MusicDiaryClient(baseURL: base, token: "tok", transport: transport), id: "diary")
        #expect(await queue.count == 0)
        #expect(transport.requests.count == 1)

        // Same configuration again: no reset, no extra request.
        await submitter.configure(sink: MusicDiaryClient(baseURL: base, token: "tok", transport: transport), id: "diary")
        #expect(transport.requests.count == 1)
    }
}
