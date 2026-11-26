import SwiftUI

struct MusicSettingsView: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Account") {
                    Button { dismiss(); store.showsYouTube = true } label: {
                        Label(store.musicSession.current?.name ?? "Sign in to YouTube Music", systemImage: "person.crop.circle")
                    }
                }
                Section("Playback") {
                    NavigationLink { MusicEqualizerView() } label: {
                        LabeledContent("Equalizer", value: store.equalizer.enabled ? (store.equalizer.mode == .manual ? store.equalizer.preset.name : "Dynamic") : "Off")
                    }.accessibilityIdentifier("equalizer-settings")
                    Toggle("Autoplay similar songs", isOn: $store.autoplayEnabled)
                    Toggle("Show queue history", isOn: $store.showQueueHistory)
                    qualityPicker("Wi-Fi audio quality", quality: $store.streamingQuality.wifi)
                    qualityPicker("Cellular audio quality", quality: $store.streamingQuality.cellular)
                    VStack(alignment: .leading) {
                        HStack { Text("Crossfade"); Spacer(); Text(store.crossfadeSeconds == 0 ? "Off" : "\(Int(store.crossfadeSeconds)) seconds").foregroundStyle(.secondary) }
                        Slider(value: $store.crossfadeSeconds, in: 0...12, step: 1).accessibilityLabel("Crossfade duration")
                    }
                    Picker("Playback speed", selection: $store.playbackRate) {
                        ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { rate in Text("\(rate, specifier: "%g")×").tag(Float(rate)) }
                    }
                    NavigationLink {
                        SleepTimerOptions()
                    } label: {
                        LabeledContent {
                            SleepTimerStatus()
                        } label: {
                            Label("Sleep timer", systemImage: "moon")
                        }
                    }
                }
                Section {
                    Toggle("Normalize volume", isOn: $store.loudness.enabled).accessibilityIdentifier("loudness-enabled")
                    #if os(iOS)
                    Toggle("Skip device speaker", isOn: $store.loudness.skipDeviceSpeaker)
                        .disabled(!store.loudness.enabled).accessibilityIdentifier("loudness-skip-speaker")
                    #endif
                    Text(store.loudnessStatus).font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("loudness-status")
                } header: { Text("Volume normalization") } footer: {
                    Text("Matches song volume using the level supplied by YouTube. Songs without a reported level stay unchanged.")
                }
                Section("Appearance") {
                    Picker("Theme", selection: $store.appearance) { ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) } }
                        .accessibilityIdentifier("appearance-theme")
                }
                Section("Downloads") {
                    Picker("Download quality", selection: Binding(
                        get: { store.downloadQuality.bitrate },
                        set: { store.downloadQuality = $0 == 128_000 ? .standard : .high }
                    )) {
                        Text("Standard").tag(128_000)
                        Text("High").tag(320_000)
                    }
                    Toggle("Wi-Fi only", isOn: $store.wifiOnlyDownloads)
                    LabeledContent("Downloaded songs", value: "\(store.snapshot.downloads?.count ?? 0)")
                }
                Section("Library") {
                    NavigationLink { MusicBackupView() } label: { Label("Backup and Restore", systemImage: "externaldrive") }
                        .accessibilityIdentifier("backup-settings")
                    Button { dismiss(); store.showsSpotifyImport = true } label: { Label("Import Spotify playlist", systemImage: "music.note.list") }
                    Button { dismiss(); store.showsImporter = true } label: { Label("Import audio files", systemImage: "square.and.arrow.down") }
                    LabeledContent("Local playlists", value: "\(store.snapshot.playlists.count)")
                }
                Section("About") {
                    Text("BitChord for Apple").font(.headline)
                    Text("Native Apple implementation based on BitChord, distributed under GPL-3.0.").font(.caption).foregroundStyle(.secondary)
                    Link("Original project and source", destination: URL(string: "https://github.com/kushagrasinghx/BitChord")!)
                }
            }.formStyle(.grouped).navigationTitle("Settings")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 520, height: 650)
        #endif
    }
    private func qualityPicker(_ title: String, quality: Binding<StreamingQuality>) -> some View {
        Picker(title, selection: Binding(
            get: { quality.wrappedValue.bitrate },
            set: { quality.wrappedValue = StreamingQuality(bitrate: $0) }
        )) {
            Text("Low").tag(64_000)
            Text("Normal").tag(128_000)
            Text("High").tag(320_000)
        }
    }
}

struct SleepTimerStatus: View {
    @EnvironmentObject private var store: MusicStore

    var body: some View {
        if store.sleepAfterTrack {
            Text("After this song")
        } else if let deadline = store.sleepDeadline {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let seconds = max(0, Int(ceil(ContinuousClock.now.duration(to: deadline) / .seconds(1))))
                Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))
                    .monospacedDigit()
            }
        } else {
            Text("Off")
        }
    }
}

struct SleepTimerOptions: View {
    @EnvironmentObject private var store: MusicStore
    @ViewState private var customMinutes = 30.0

    var body: some View {
        Form {
            Section {
                LabeledContent("Timer") { SleepTimerStatus() }
                Button("After this song") { store.setSleepTimer(minutes: 0) }
                    .disabled(store.queue.current == nil)
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    Button("\(minutes) minutes") { store.setSleepTimer(minutes: minutes) }
                }
            }
            Section("Custom duration") {
                LabeledContent("Duration", value: Duration.seconds(Int(customMinutes) * 60)
                    .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
                Slider(value: $customMinutes, in: 5...720, step: 5)
                    .accessibilityLabel("Custom duration")
                    .accessibilityValue("\(Int(customMinutes)) minutes")
                Button("Start custom timer") { store.setSleepTimer(minutes: Int(customMinutes)) }
            }
            Section {
                Toggle("Fade out before stopping", isOn: $store.sleepTimerFadeOut)
                Button("Turn off timer", role: .destructive) { store.setSleepTimer(minutes: nil) }
                    .disabled(store.sleepDeadline == nil && !store.sleepAfterTrack)
            }
        }
        .navigationTitle("Sleep timer")
    }
}

struct PlayerSleepTimerSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SleepTimerOptions()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        #if os(macOS)
        .frame(width: 430, height: 510)
        #endif
    }
}
