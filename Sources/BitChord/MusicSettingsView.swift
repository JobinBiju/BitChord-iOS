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
                    Picker("Audio quality", selection: $store.audioQuality) {
                        Text("Low").tag(64_000)
                        Text("Normal").tag(128_000)
                        Text("High").tag(320_000)
                    }
                    VStack(alignment: .leading) {
                        HStack { Text("Crossfade"); Spacer(); Text(store.crossfadeSeconds == 0 ? "Off" : "\(Int(store.crossfadeSeconds)) seconds").foregroundStyle(.secondary) }
                        Slider(value: $store.crossfadeSeconds, in: 0...12, step: 1).accessibilityLabel("Crossfade duration")
                    }
                    Picker("Playback speed", selection: $store.playbackRate) {
                        ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { rate in Text("\(rate, specifier: "%g")×").tag(Float(rate)) }
                    }
                    Menu {
                        ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in Button("\(minutes) minutes") { store.setSleepTimer(minutes: minutes) } }
                        Button("After this song") { store.setSleepTimer(minutes: 0) }
                        Button("Turn off", role: .destructive) { store.setSleepTimer(minutes: nil) }
                    } label: {
                        HStack {
                            Label("Sleep timer", systemImage: "moon")
                            Spacer()
                            if store.sleepAfterTrack { Text("After this song").foregroundStyle(.secondary) }
                            else if let deadline = store.sleepDeadline { Text(deadline, style: .timer).foregroundStyle(.secondary) }
                            else { Text("Off").foregroundStyle(.secondary) }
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
                Section("Library") {
                    NavigationLink { MusicBackupView() } label: { Label("Backup and Restore", systemImage: "externaldrive") }
                        .accessibilityIdentifier("backup-settings")
                    Button { dismiss(); store.showsSpotifyImport = true } label: { Label("Import Spotify playlist", systemImage: "music.note.list") }
                    Button { dismiss(); store.showsImporter = true } label: { Label("Import audio files", systemImage: "square.and.arrow.down") }
                    LabeledContent("Downloaded songs", value: "\(store.snapshot.downloads?.count ?? 0)")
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
}
