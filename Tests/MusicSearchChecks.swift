import Foundation

@MainActor enum MusicSearchChecks {
    private actor MixServer {
        var requests: [URLRequest] = []
        var pending: [CheckedContinuation<Data, Error>] = []
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url!
            let data: Data
            if url.path == "/" || url.path.isEmpty {
                data = Data(#"{"INNERTUBE_CLIENT_VERSION":"1.fixture"}"#.utf8)
            } else if url.path.hasSuffix("/next") {
                requests.append(request)
                // Deliberately ignore cancellation until the response arrives,
                // to exercise the store's stale-response guard too.
                data = try await withCheckedThrowingContinuation { pending.append($0) }
            } else { throw URLError(.notConnectedToInternet) }
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        func finish(_ data: Data?) {
            guard !pending.isEmpty else { return }
            let response = pending.removeFirst()
            if let data { response.resume(returning: data) }
            else { response.resume(throwing: URLError(.notConnectedToInternet)) }
        }
        func count() -> Int { requests.count }
    }
    private static func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<200 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
    static func run(root: URL) async -> [CoreChecks.Step] {
        var results: [CoreChecks.Step] = []
        func check(_ name: String, _ pass: Bool, _ detail: String) { results.append(.init(step: name, passed: pass, detail: detail)) }
        func fixture(_ name: String) throws -> YTObject { try YouTubeMusicParser.decode(Data(contentsOf: root.appendingPathComponent("innertube/\(name).json"))) }
        do {
            let raw = try fixture("search-top-song")
            let top = YTJSON.renderers(raw, named: "musicCardShelfRenderer")[0]
            let expectedID = YTJSON.object(top, "onTap", "watchEndpoint")["videoId"] as? String
            let all = YouTubeMusicParser.searchPage(raw)
            check("search keeps the promoted song first", all.tracks.first?.videoID == expectedID && all.tracks.first?.title == "Halo" && all.tracks.first?.artist == "Aleksandra Prijovic",
                "A captured public Halo response retains its server-ranked top card and credits instead of starting with a lower shelf")
            check("mixed search excludes nonmusic uploads", all.items.count == 5 && all.tracks.count == 4 && !all.items.contains { $0.title.contains("Review") },
                "Songs and an album survive in server order; gaming podcasts, user profiles, and videos do not enter music results")
            let videos = YouTubeMusicParser.searchPage(raw, filter: .videos)
            check("video results remain available explicitly", videos.tracks.count == 1 && videos.tracks.first?.artist == "Emma Heesters",
                "The Videos category retains its video while excluding songs, albums, and podcasts")
            let artist = YouTubeMusicParser.searchPage(try fixture("search-all"))
            check("search keeps the promoted artist and row credits", artist.items.first?.kind == "Artist" && artist.items.first?.title == "Radiohead" && artist.tracks.prefix(3).allSatisfy { $0.artist == "Radiohead" && $0.artistID == artist.items.first?.browseID },
                "Artist-card songs inherit the card's credit and navigation identity")
            let suggestions = YouTubeMusicParser.searchSuggestions(try fixture("search-suggestions"))
            check("typeahead preserves live entity ranking", !suggestions.queries.isEmpty && suggestions.items.first?.title == "Radiohead" && suggestions.items.compactMap(\.track).map(\.title) == ["Let Down", "No Surprises", "Creep", "Everything In Its Right Place"],
                "Signed-in suggestions include playable songs and artist cards, not only query strings")
            let selectedTabs: YTObject = ["contents": ["tabs": [
                ["tabRenderer": ["selected": false, "content": try fixture("search-all")]],
                ["tabRenderer": ["selected": true, "content": raw]]
            ]]]
            check("search ignores unselected tabs", YouTubeMusicParser.searchPage(selectedTabs).items.map(\.id) == all.items.map(\.id),
                "A background Library tab cannot reorder or add rows to the selected search")
            let duplicate: YTObject = ["contents": [raw, raw]]
            check("search deduplicates without reranking", YouTubeMusicParser.searchPage(duplicate).items.map(\.id) == all.items.map(\.id),
                "Repeated cards or shelves keep the first server-ranked occurrence")

            let radioRoot = try fixture("next-radio")
            var audio = YTJSON.renderers(radioRoot, named: "playlistPanelVideoRenderer")[0]
            var video = audio; video["videoId"] = "alternate-video"
            video["navigationEndpoint"] = ["watchEndpoint": ["watchEndpointMusicSupportedConfigs": ["watchEndpointMusicConfig": ["musicVideoType": "MUSIC_VIDEO_TYPE_OMV"]]]]
            audio["navigationEndpoint"] = ["watchEndpoint": ["watchEndpointMusicSupportedConfigs": ["watchEndpointMusicConfig": ["musicVideoType": "MUSIC_VIDEO_TYPE_ATV"]]]]
            let paired: YTObject = ["playlistPanelRenderer": ["contents": [
                ["playlistPanelVideoWrapperRenderer": ["primaryRenderer": ["playlistPanelVideoRenderer": video], "counterpart": [["counterpartRenderer": ["playlistPanelVideoRenderer": audio]]]]],
                ["playlistPanelVideoRenderer": audio]
            ]], "relatedShelf": raw]
            check("song mix chooses one audio version and scopes its queue", YouTubeMusicParser.watchQueue(paired).tracks.map(\.videoID) == [audio["videoId"] as? String],
                "The song/video pair yields one audio entry; unrelated shelves and duplicate rows stay outside Up Next")

            let recorder = RequestRecorder()
            let radioData = try Data(contentsOf: root.appendingPathComponent("innertube/next-radio.json"))
            let client = YouTubeMusicClient(http: YouTubeHTTP { request in
                await recorder.record(request)
                return (request.url!.path.hasSuffix("/next") ? radioData : Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
            let cookie = HTTPCookie(properties: [.name: "SAPISID", .value: "test-only", .domain: ".youtube.com", .path: "/"])!
            await client.setSession(YouTubeMusicSession(id: "search-account", name: "Fixture", cookies: [YouTubeCookie(cookie)], authUser: "2", pageID: "selected-channel", dataSyncID: "delegated-user", clientVersion: "1.fixture"))
            _ = try await client.search("Halo")
            _ = try await client.search("Halo", personalized: true)
            _ = try await client.search("Halo", continuation: "more", personalized: true)
            _ = try await client.suggestions("Hal")
            let mix = try await client.radio("seed")
            let requests = await recorder.requests
            check("search personalizes only explicit submissions", requests[0].value(forHTTPHeaderField: "Authorization") == nil && requests.dropFirst().allSatisfy { $0.value(forHTTPHeaderField: "Authorization")?.hasPrefix("SAPISIDHASH ") == true && $0.value(forHTTPHeaderField: "X-Goog-PageId") == "selected-channel" },
                "Submitted search, pagination, suggestions, and radio carry the selected account; partial fallback search remains anonymous")
            let body = try YouTubeMusicParser.decode(requests.last!.httpBody!)
            check("song mixes request the YouTube Music radio playlist", body["videoId"] as? String == "seed" && body["playlistId"] as? String == "RDAMVMseed" && body["isAudioOnly"] as? Bool == true && mix.tracks.count == 50,
                "The signed next request asks for the seed's music mix and reads its actual watch queue")

            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BitChord-search-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            let server = MixServer()
            let store = MusicStore(storage: LibraryStorage(directory: directory), resources: directory,
                http: YouTubeHTTP { try await server.send($0) }, systemIntegration: false)
            store.autoplayEnabled = false // An explicit song mix still gets its initial queue.
            let seed = mix.tracks[0], other = mix.tracks[1]
            store.playFromSearch(seed)
            check("search starts only the selected song immediately", store.queue.entries.map(\.track.id) == [seed.id],
                "No network wait and no remaining search results enter the initial queue")
            let started = await eventually { await server.count() == 1 }
            check("search requests a mix immediately", started, "Recommendations start without waiting for playback to reach the end")
            store.seek(42); store.pause()
            store.enqueue(other, next: true)
            let occurrence = store.queue.entries.first?.id
            await server.finish(radioData)
            let loaded = await eventually { store.queue.entries.count == mix.tracks.count }
            check("mix appends without restarting playback or replacing edits", loaded && store.queue.entries.first?.id == occurrence && store.position == 42 && store.queue.upcoming.first?.track.id == other.id && Set(store.queue.entries.map(\.track.id)).count == store.queue.entries.count,
                "The playing occurrence, elapsed time, pause state, manual Play Next, and deduplication survive the asynchronous response")
            check("recommended queue follows server order", store.queue.upcoming.dropFirst().map(\.track.id) == mix.tracks.filter { $0.id != seed.id && $0.id != other.id }.map(\.id),
                "Remaining recommendations retain the server's order")

            store.playFromSearch(seed)
            let secondStarted = await eventually { await server.count() == 2 }
            store.play([seed, other], at: 1)
            let albumEntries = store.queue.entries.map(\.id)
            await server.finish(radioData)
            try? await Task.sleep(for: .milliseconds(80))
            check("late mix cannot overwrite a new playlist", secondStarted && store.queue.entries.map(\.id) == albumEntries && store.current.id == other.id,
                "Switching to an ordered collection cancels and invalidates the outstanding search mix")
            store.playFromSearch(seed)
            let thirdStarted = await eventually { await server.count() == 3 }
            store.playFromSearch(seed)
            let fourthStarted = await eventually { await server.count() == 4 }
            await server.finish(radioData)
            try? await Task.sleep(for: .milliseconds(80))
            check("reselecting the same song rejects its previous mix", thirdStarted && fourthStarted && store.queue.entries.count == 1,
                "A new queue occurrence is protected even when the song ID is identical")
            await server.finish(nil)
            let failed = await eventually { store.message?.contains("Could not load song recommendations") == true }
            check("mix failure keeps the chosen song", failed && store.queue.entries.map(\.track.id) == [seed.id],
                "A failed recommendation request leaves the selection intact and reports the loading failure")
            store.pause()
        } catch { check("search regression setup", false, error.localizedDescription) }
        return results
    }
}
