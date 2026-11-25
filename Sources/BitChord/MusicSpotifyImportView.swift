import SwiftUI

struct MusicSpotifyImportView: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: SpotifyImportModel
    @ViewState private var saving = false
    init(api: YouTubeMusicClient, http: YouTubeHTTP) { _model = StateObject(wrappedValue: SpotifyImportModel(api: api, http: http)) }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("Bring a public Spotify playlist into your music library.").font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    TextField("Spotify playlist link", text: $model.input).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                        .disabled(model.loading || model.resolving || saving)
                        .onSubmit { if !model.loading && !model.resolving { model.load() } }
                    Button("Find Songs") { model.load() }.buttonStyle(.borderedProminent)
                        .disabled(SpotifyPlaylistImporter.playlistID(model.input) == nil || model.loading || model.resolving || saving)
                }
                Picker("Preferred language", selection: $model.language) {
                    ForEach(SpotifyPlaylistImporter.languages, id: \.self) { Text($0) }
                }.disabled(model.loading || model.resolving || saving)
                if let error = model.error { Text(error).font(.callout).foregroundStyle(.red) }
                if let warning = model.warning { Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary) }
                if model.loading {
                    ScrollView { CatalogLoadingView(style: .rows) }
                } else if !model.rows.isEmpty {
                    TextField("Playlist name", text: $model.title).textFieldStyle(.roundedBorder).font(.headline)
                    if model.resolving {
                        HStack {
                            ProgressView("Matching \(model.completed) of \(model.rows.count) songs", value: Double(model.completed), total: Double(model.rows.count))
                            Button("Cancel") { model.cancel() }
                        }
                    } else {
                        let missing = model.rows.filter { $0.searched && $0.match == nil }.count
                        let pending = model.rows.filter { !$0.searched }.count
                        let uncertain = model.rows.filter { $0.match != nil && !$0.confident }.count
                        Text("\(model.selected.count) selected · \(missing) unmatched\(uncertain > 0 ? " · \(uncertain) to review" : "")\(pending > 0 ? " · \(pending) not searched" : "")").font(.caption).foregroundStyle(.secondary)
                    }
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach($model.rows) { $row in
                                HStack(alignment: .top, spacing: 12) {
                                    if row.match != nil { Toggle("Include \(row.source.title)", isOn: $row.included).labelsHidden().toggleStyle(ImportSelectionToggle(title: "Include \(row.source.title)")).frame(width: 26) }
                                    else { Image(systemName: row.searched ? "minus.circle" : "clock").foregroundStyle(.secondary).frame(width: 26) }
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(row.source.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                        Text(row.source.artist).font(.caption).foregroundStyle(.secondary)
                                        if let match = row.match {
                                            Text("\(match.title) · \(match.artist)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                            if !row.confident { Label("Review this match", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange) }
                                        } else if row.searched {
                                            Text(row.error ?? "No YouTube Music match").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    if let match = row.match {
                                        MusicArtwork(url: match.artworkURL).frame(width: 42, height: 42).clipShape(RoundedRectangle(cornerRadius: 6))
                                        Button { store.play(match) } label: { Image(systemName: "play.circle").font(.title2) }.buttonStyle(.plain).accessibilityLabel("Preview \(match.title)")
                                    }
                                }.padding(.vertical, 12)
                                Divider()
                            }
                        }
                    }
                    HStack {
                        Button("Save on This Device") { save(toYouTube: false) }.buttonStyle(.bordered)
                        Spacer()
                        if store.musicSession.connected {
                            Button(saving ? "Saving…" : "Save to YouTube Music") { save(toYouTube: true) }.buttonStyle(.borderedProminent)
                        }
                    }.disabled(model.selected.isEmpty || model.resolving || saving || model.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else { Spacer() }
            }.padding(24).navigationTitle("Import Spotify Playlist")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.cancel(); dismiss() }.disabled(saving) } }
        }.onDisappear { model.cancel() }.interactiveDismissDisabled(saving)
        #if os(macOS)
        .frame(width: 620, height: 730)
        #endif
    }
    private func save(toYouTube: Bool) {
        let title = model.title.trimmingCharacters(in: .whitespacesAndNewlines), tracks = model.selected
        guard !title.isEmpty, !tracks.isEmpty else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                if toYouTube {
                    await store.music.api.setSession(store.musicSession.current)
                    _ = try await store.music.api.createPlaylist(title, videoIDs: tracks.compactMap(\.videoID))
                    store.toast("Playlist imported to YouTube Music")
                    dismiss(); await store.music.loadLibrary()
                } else {
                    let playlist = SavedPlaylist(name: title, trackIDs: tracks.map(\.id))
                    tracks.forEach { store.remember($0) }
                    store.snapshot.playlists.append(playlist); store.persist()
                    store.selectTab(.library)
                    store.collection = MusicCollection(id: playlist.id.uuidString, title: title, subtitle: "Your playlist · \(tracks.count) songs", artwork: 0, trackIDs: playlist.trackIDs)
                    store.toast("Playlist imported"); dismiss()
                }
            } catch { model.error = error.localizedDescription }
        }
    }
}

private struct ImportSelectionToggle: ToggleStyle {
    var title: String
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle").font(.title3) }
            .buttonStyle(.plain).accessibilityLabel(title)
            .accessibilityValue(configuration.isOn ? "Included" : "Excluded")
            .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}
