import AMPCore
import LastFM
import SwiftUI

/// The "Scrobbling" tab: where plays go (Last.fm directly or music-diary), the account for that
/// destination, and the rules for when a play counts.
struct LastFMSettingsView: View {
    @Bindable var model: AppModel
    @State private var diaryURL = ""
    @State private var diaryToken = ""

    private var scrobbling: Binding<ScrobbleSettings> { $model.settings.scrobbling }
    private var rules: ScrobbleSettings { model.settings.scrobbling }

    var body: some View {
        Form {
            Section {
                Picker("Scrobble to", selection: scrobbling.destination) {
                    Text("Last.fm (direct)").tag(ScrobbleDestination.lastFM)
                    Text("music-diary").tag(ScrobbleDestination.musicDiary)
                }
                .pickerStyle(.radioGroup)
            } footer: {
                Text(rules.destination == .lastFM
                     ? "Plays go straight to Last.fm. music-diary (and dta32.my.id's now playing) won't see them; they can be backfilled later from a Last.fm export."
                     : "Plays go to your music-diary server, which keeps the history, shows now playing on dta32.my.id and forwards them to Last.fm. Only one destination is used at a time, so nothing is scrobbled twice.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            switch rules.destination {
            case .lastFM:
                Section("Last.fm account") {
                    account
                }
            case .musicDiary:
                musicDiary
            }

            Section {
                Toggle("Scrobbling on", isOn: scrobbling.enabled)
                Toggle("Show “Scrobbling now” on my profile", isOn: scrobbling.sendNowPlaying)
            }

            Section {
                LabeledContent("Scrobble after") {
                    HStack(spacing: 8) {
                        Slider(value: scrobbling.thresholdPercent, in: 1...100, step: 1)
                            .frame(width: 180)
                        TextField("", value: percentBinding, format: .number.precision(.fractionLength(0)))
                            .frame(width: 44)
                            .multilineTextAlignment(.trailing)
                            .textFieldStyle(.roundedBorder)
                        Text("% of the track")
                    }
                }
                Toggle("…or after a fixed time, whichever comes first", isOn: scrobbling.capEnabled)
                if rules.capEnabled {
                    DurationField(title: "Time", seconds: scrobbling.capSeconds, range: 10...1200, step: 15)
                }
                DurationField(title: "Minimum track length", seconds: scrobbling.minTrackLength, range: 0...600, step: 5)
            } header: {
                Text("When does a play count?")
            } footer: {
                Text(ruleSummary)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Picker("Submit", selection: scrobbling.submitTiming) {
                    Text("As soon as the threshold is reached").tag(SubmitTiming.atThreshold)
                    Text("When the track ends or is skipped").tag(SubmitTiming.atTrackEnd)
                }
                .pickerStyle(.radioGroup)
                Toggle("Scrobble repeats of the same track", isOn: scrobbling.scrobbleRepeats)
                Toggle("Send album artist", isOn: scrobbling.sendAlbumArtist)
            } footer: {
                Text(rules.submitTiming == .atThreshold
                     ? "Counts even if you quit or skip later. Only listening time counts; seeking and pauses don't."
                     : "Lets you skip (or pause scrobbling) before the end to avoid scrobbling a track.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Queue") {
                LabeledContent("Waiting to be sent", value: "\(model.scrobbleStatus.queued)")
                if model.scrobbleStatus.queued > 0 {
                    Button("Send now", action: { model.flushScrobbles() })
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var musicDiary: some View {
        Section {
            LabeledContent("Server") {
                HStack {
                    TextField("", text: $diaryURL, prompt: Text("https://api.dta32.my.id"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { saveURL() }
                    Button("Save", action: { saveURL() })
                        .disabled(diaryURL == rules.musicDiaryURL)
                }
            }
            if !diaryURL.isEmpty, MusicDiaryClient.normalizedBaseURL(diaryURL) == nil {
                Text("Not a valid http(s) URL.").font(.caption).foregroundStyle(.red)
            }
            LabeledContent("Token") {
                HStack {
                    SecureField("", text: $diaryToken, prompt: Text(model.hasMusicDiaryToken ? "saved in Keychain" : "WRITE_TOKEN"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { saveToken() }
                    Button("Save", action: { saveToken() })
                        .disabled(diaryToken.isEmpty)
                    if model.hasMusicDiaryToken {
                        Button("Remove", role: .destructive, action: { model.setMusicDiaryToken("") })
                    }
                }
            }
            HStack {
                Button("Test connection", action: { model.testMusicDiaryConnection() })
                    .disabled(model.musicDiaryTest == .testing)
                switch model.musicDiaryTest {
                case .idle: EmptyView()
                case .testing: ProgressView().controlSize(.small)
                case .ok: Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed(let message): Text(message).foregroundStyle(.red).lineLimit(2)
                }
            }
            if model.scrobbleStatus.status == .needsReconnect {
                Text("music-diary rejected the token. Save the current WRITE_TOKEN to resume.").foregroundStyle(.red)
            }
        } header: {
            Text("music-diary server")
        } footer: {
            Text("The token is the server's WRITE_TOKEN (dta32-site-backend secret). It's kept in your login Keychain.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { diaryURL = rules.musicDiaryURL }
    }

    private func saveURL() {
        guard let url = MusicDiaryClient.normalizedBaseURL(diaryURL) else { return }
        diaryURL = url.absoluteString
        model.settings.scrobbling.musicDiaryURL = url.absoluteString
    }

    private func saveToken() {
        guard !diaryToken.isEmpty else { return }
        model.setMusicDiaryToken(diaryToken)
        diaryToken = ""
    }

    @ViewBuilder private var account: some View {
        if !model.lastFMConfigured {
            Text("No Last.fm API key was configured at build time. Add LASTFM_API_KEY and LASTFM_SHARED_SECRET to Config/Secrets.xcconfig and rebuild.")
                .foregroundStyle(.secondary)
        } else if let session = model.lastFMSession {
            LabeledContent("Connected as") {
                HStack {
                    Link(session.username, destination: URL(string: "https://www.last.fm/user/\(session.username)")!)
                    Button("Disconnect", role: .destructive, action: { model.disconnectLastFM() })
                }
            }
            if model.scrobbleStatus.status == .needsReconnect {
                HStack {
                    Text("Last.fm rejected the session. Reconnect to resume.").foregroundStyle(.red)
                    Button("Reconnect", action: { model.connectLastFM() })
                }
            }
        } else {
            switch model.lastFMAuth {
            case .idle:
                HStack {
                    Text("Not connected")
                    Spacer()
                    Button("Connect Last.fm…", action: { model.connectLastFM() })
                        .buttonStyle(.borderedProminent)
                }
            case .waitingForApproval:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Click “Yes, allow access” in your browser…")
                    Spacer()
                    Button("Cancel", action: { model.cancelLastFMConnect() })
                }
            case .failed(let message):
                VStack(alignment: .leading) {
                    Text(message).foregroundStyle(.red)
                    Button("Try again", action: { model.connectLastFM() })
                }
            }
        }
    }

    private var percentBinding: Binding<Double> {
        Binding(get: { rules.thresholdPercent }, set: { model.settings.scrobbling.thresholdPercent = min(max($0, 1), 100) })
    }

    private var ruleSummary: String {
        let percent = Int(rules.thresholdPercent)
        var text = "A track counts after you've listened to \(percent)% of it"
        if rules.capEnabled { text += " or \(rules.capSeconds.clockString), whichever comes first" }
        text += ". Tracks shorter than \(rules.minTrackLength.clockString) are never scrobbled."
        let official = rules.thresholdPercent == 50 && rules.capEnabled && rules.capSeconds == 240 && rules.minTrackLength == 30
        if official { text += " (Last.fm's official rule.)" }
        return text
    }
}
