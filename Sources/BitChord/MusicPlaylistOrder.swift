// Playlist occurrence ordering adapted from BitChord. GPL-3.0.
import SwiftUI

struct MusicPlaylistMove: Equatable {
    var entryID: String
    var before: String?
    var action: YTObject {
        var value: YTObject = ["action": "ACTION_MOVE_VIDEO_BEFORE", "setVideoId": entryID]
        if let before { value["movedSetVideoIdSuccessor"] = before }
        return value
    }
}

enum MusicPlaylistOrder {
    static func moves(from original: [String], to desired: [String]) throws -> [MusicPlaylistMove] {
        guard Set(original).count == original.count, Set(original) == Set(desired), original.count == desired.count else {
            throw YouTubeMusicError.refused("Refresh the playlist before reordering its songs.")
        }
        var current = original
        var result: [MusicPlaylistMove] = []
        for index in desired.indices where current[index] != desired[index] {
            guard let from = current.firstIndex(of: desired[index]) else { throw YouTubeMusicError.badResponse }
            result.append(MusicPlaylistMove(entryID: desired[index], before: current[index]))
            current.insert(current.remove(at: from), at: index)
        }
        return result
    }
}

struct MusicPlaylistOrderView: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var music: YouTubeMusicStore
    @ViewState private var tracks: [Track] = []
    @ViewState private var original: [Track] = []
    @ViewState private var item: MusicItem?
    @ViewState private var loading = true
    @ViewState private var saving = false
    @ViewState private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let error { Text(error).font(.callout).foregroundStyle(.red).padding(.horizontal) }
                if loading { ProgressView("Loading every song…").frame(maxHeight: .infinity) }
                else {
                    List {
                        ForEach(Array(tracks.enumerated()), id: \.element.playlistEntryID) { index, track in
                            HStack(spacing: 12) {
                                Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 28)
                                TrackArtwork(track: track).frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 6))
                                VStack(alignment: .leading) { Text(track.title).lineLimit(1); Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                Spacer()
                                #if os(macOS)
                                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                                #endif
                            }.padding(.vertical, 4)
                        }.onMove { source, destination in tracks.move(fromOffsets: source, toOffset: destination) }
                    }
                    #if os(iOS)
                    .environment(\.editMode, .constant(.active))
                    #endif
                    .disabled(saving)
                }
            }.navigationTitle("Reorder Songs")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                    ToolbarItem(placement: .confirmationAction) { Button(saving ? "Saving…" : "Save") { save() }.disabled(loading || saving || error != nil) }
                }
        }.task { await load() }.interactiveDismissDisabled(saving)
        #if os(macOS)
        .frame(width: 540, height: 600)
        #endif
    }
    private func load() async {
        item = music.detailItem
        defer { loading = false }
        guard let item, let id = item.browseID else { return }
        do {
            let values: [Track]
            if music.detail?.continuation != nil { values = try await music.api.allTracks(id, params: item.params) }
            else { values = music.detail?.tracks ?? [] }
            guard values.allSatisfy({ $0.playlistEntryID != nil }) else {
                throw YouTubeMusicError.refused("YouTube did not provide the playlist entries needed to reorder these songs. Refresh the playlist and try again.")
            }
            tracks = values; original = values
        } catch { self.error = error.localizedDescription }
    }
    private func save() {
        guard let item, let id = item.browseID else { return }
        saving = true; error = nil
        Task {
            defer { saving = false }
            do {
                let moves = try MusicPlaylistOrder.moves(from: original.compactMap(\.playlistEntryID), to: tracks.compactMap(\.playlistEntryID))
                if !moves.isEmpty { try await music.api.editPlaylist(id, actions: moves.map(\.action)) }
                if music.detailItem?.id == item.id { music.detail?.items = tracks.map(MusicItem.song); music.detail?.continuation = nil }
                store.toast("Playlist order saved"); dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
