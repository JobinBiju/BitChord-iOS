import Foundation

enum SpotifyImportChecks {
    @MainActor static func run(root: URL) async -> [CoreChecks.Step] {
        var results: [CoreChecks.Step] = []
        func check(_ name: String, _ passed: Bool, _ detail: String) {
            results.append(.init(step: name, passed: passed, detail: detail))
        }
        func song(_ title: String, _ artist: String, _ duration: Double = 0, _ album: String = "", explicit: Bool? = nil) -> Track {
            Track(id: UUID().uuidString, title: title, artist: artist, album: album, duration: duration, artwork: 0, explicit: explicit)
        }
        func matches(_ candidate: Track, _ title: String, _ artist: String, _ duration: Double? = nil) -> Bool {
            MusicTrackMatcher.score(candidate, target: .init(title: title, artist: artist, duration: duration)) != nil
        }
        // Recording-identity regressions from the reference TrackMatcher tests.
        check("import title packaging", [
            matches(song("Bohemian Rhapsody (Remastered 2011)", "Queen"), "Bohemian Rhapsody", "Queen"),
            matches(song("Sunflower", "Post Malone, Swae Lee"), "Sunflower (feat. Swae Lee)", "Post Malone"),
            matches(song("Don't Stop Me Now", "QUEEN"), "Dont Stop Me Now", "Queen"),
            matches(song("Paniyon Sa", "Atif Aslam, Tulsi Kumar", 247), "Paniyon Sa (From \"Satyameva Jayate\")", "Atif Aslam", 247),
            matches(song("Tum Hi Ho", "Arijit Singh"), "Tum Hi Ho Full Song", "Arijit Singh"),
            matches(song("Kesariya", "Arijit Singh"), "Kesariya - Brahmastra | Official Video", "Arijit Singh"),
            matches(song("Believer", "Imagine Dragons"), "Imagine Dragons - Believer", "Imagine Dragons"),
            matches(song("Africa", "Toto"), "Africa (Album Version)", "Toto"),
            matches(song("Clocks", "Coldplay"), "Clocks (Radio Edit)", "Coldplay")
        ].allSatisfy { $0 }, "Film, guest, upload and neutral release labels retain the recording identity")
        check("import different recordings rejected", [
            !matches(song("The Show Must Go On", "Queen"), "Bohemian Rhapsody", "Queen"),
            !matches(song("Hurt", "Johnny Cash"), "Hurt", "Nine Inch Nails"),
            !matches(song("No One Knows", "Queens of the Stone Age"), "No One Knows", "Queen"),
            !matches(song("Shape of You (Acoustic)", "Ed Sheeran"), "Shape of You", "Ed Sheeran"),
            !matches(song("Shape of You", "Ed Sheeran"), "Shape of You (Acoustic)", "Ed Sheeran"),
            !matches(song("Faded", "Alan Walker"), "Faded (Slowed + Reverb)", "Alan Walker"),
            !matches(song("Apna Bana Le - Arijit Singh Vocals Only", "Arijit Singh, Sachin-Jigar"), "Apna Bana Le (From \"Bhediya\")", "Arijit Singh"),
            matches(song("Creep (Live)", "Radiohead"), "Creep [Live]", "Radiohead"),
            !matches(song("Kesariya", "Arijit Singh", 240, "Kesariya (Instrumental)"), "Kesariya", "Arijit Singh", 240)
        ].allSatisfy { $0 }, "Whole artist names and symmetric take markers reject covers, acoustic and instrumental substitutions")
        check("import runtime and credits", [
            matches(song("Numb / Encore", "Jay-Z & Linkin Park"), "Numb / Encore", "Linkin Park"),
            matches(song("Jhak Maar Ke", "Neeraj Shridhar", 233), "Jhak Maar Ke", "Pritam", 233),
            !matches(song("Jhak Maar Ke", "Leo Lz Mix", 241), "Jhak Maar Ke", "Pritam", 233),
            !matches(song("Jhak Maar Ke", "Neeraj Shridhar"), "Jhak Maar Ke", "Pritam"),
            !matches(song("Levitating", "Dua Lipa", 3612), "Levitating", "Dua Lipa", 203),
            matches(song("Levitating", "Dua Lipa", 205), "Levitating", "Dua Lipa", 203),
            matches(song("Clair de Lune", "Debussy"), "Clair de Lune", "")
        ].allSatisfy { $0 }, "Shared credits, exact-runtime composer credits and long-loop rejection match the original")
        check("import Unicode identity", [
            matches(song("夜に駆ける", "YOASOBI", 260), "夜 に 駆ける！", "YOASOBI", 261),
            matches(song("좋은 날", "IU"), "좋은날", "IU"),
            !matches(song("愛情", "Artist"), "愛", "Artist"),
            !matches(song("봄날", "Artist"), "봄", "Artist"),
            matches(song("Simarik", "Tarkan"), "Şımarık", "Tarkan"),
            matches(song("Şımarık", "Tarkan"), "Simarik", "Tarkan"),
            matches(song("Nilüfer", "Muslum Gurses"), "Nilüfer", "Müslüm Gürses"),
            MusicTrackMatcher.foldLatin("दिल") != MusicTrackMatcher.foldLatin("दल"),
            matches(song("Love", "Singer", 173), "愛(Love)", "Singer", 174),
            matches(song("Love (愛)", "Singer", 173), "愛", "Singer", 174),
            !matches(song("Night", "Singer", 260), "夜に駆ける (Racing Into The Night)", "Singer", 260),
            matches(song("Tōkyō", "Singer"), "東京 (Tōkyō)", "Singer"),
            MusicTrackMatcher.romaji("コイコガレ") == "koikogare",
            MusicTrackMatcher.romaji("しゃしん") == "shashin",
            MusicTrackMatcher.romaji("がっこう") == "gakkou"
        ].allSatisfy { $0 }, "Accents, CJK spacing, translations and kana preserve the reference matching rules")
        let vouched = song("Jhak Maar Ke", "Some Uploader", 233)
        let credited = song("Jhak Maar Ke", "Neeraj Shridhar", 233)
        let wantedAlbum = song("Brown Rang", "Yo Yo Honey Singh", 179, "International Villager")
        let otherAlbum = song("Brown Rang", "Yo Yo Honey Singh", 174, "Chaar Ikke")
        check("import best recording ranking",
              MusicTrackMatcher.best([vouched, credited], target: .init(title: "Jhak Maar Ke", artist: "Pritam, Neeraj Shridhar", duration: 233))?.id == credited.id &&
              MusicTrackMatcher.best([otherAlbum, wantedAlbum], target: .init(title: "Brown Rang", artist: "Yo Yo Honey Singh", duration: 175, album: "International Villager"))?.id == wantedAlbum.id &&
              MusicTrackMatcher.score(song("Song", "Singer", 180, explicit: false), target: .init(title: "Song", artist: "Singer", duration: 180, explicit: true)) == nil,
              "Credited artists and known releases win ties; known explicit flags must agree")
        let fallback = song("Different song", "Other artist")
        let reviewed = SpotifyPlaylistImporter.match([fallback], source: .init(title: "Song", artist: "Artist"), language: "No Preference")
        check("import fallback marked for review", reviewed.track?.id == fallback.id && !reviewed.confident, "The original first-hit fallback is surfaced as an uncertain match")

        do {
            let id = "37i9dQZF1DXcBWIGoYBM5M"
            let good = ["https://open.spotify.com/playlist/\(id)", "  https://open.spotify.com/playlist/\(id)?si=abc123  ", "https://open.spotify.com/intl-id/playlist/\(id)", "spotify:playlist:\(id)"]
            let bad = ["https://open.spotify.com/album/\(id)", "https://notspotify.com/playlist/\(id)", "https://spotify.com.evil.invalid/playlist/\(id)", "ftp://open.spotify.com/playlist/\(id)", "https://open.spotify.com/playlist/short", ""]
            check("Spotify playlist links", good.allSatisfy { SpotifyPlaylistImporter.playlistID($0) == id } && bad.allSatisfy { SpotifyPlaylistImporter.playlistID($0) == nil }, "Links, locale prefixes and URIs parse; unrelated hosts and invalid IDs do not")
            let captured = try SpotifyPlaylistImporter.parsePage(YouTubeMusicParser.decode(Data(contentsOf: root.appendingPathComponent("spotify/fetch-playlist.json"))))
            check("Spotify captured playlist", captured.count == 25 && captured.total == 50 && captured.tracks.first?.title == "Flashing Lights" && captured.tracks.first?.artist == "Kanye West, Dwele" && captured.tracks.first?.duration == 237.506 && captured.tracks.first?.explicit == true, "Original captured web-player page retains title, all credited artists, duration and explicit status")
            let duplicate: YTObject = ["title": "Song", "subtitle": "Artist", "duration": 180000]
            let embed = try embedHTML(tracks: [duplicate, duplicate])
            let parsed = try SpotifyPlaylistImporter.parseEmbed(embed)
            check("Spotify embed duplicate occurrences", parsed.playlist.tracks.count == 2 && parsed.playlist.tracks.map(\.duration) == [180, 180], "Script attribute order and quote styles parse without deduplicating playlist entries")
            do { _ = try SpotifyPlaylistImporter.parseEmbed("<html>Private playlist</html>"); check("Spotify unavailable playlist", false, "Accepted a missing playlist") }
            catch { check("Spotify unavailable playlist", true, "Missing or private playlist produces an actionable error") }

            let recorder = RequestRecorder()
            let firstPage = try embedHTML(tracks: Array(repeating: duplicate, count: 100), token: "synthetic-test-token")
            let lastPage = try JSONSerialization.data(withJSONObject: ["data": ["playlistV2": ["content": ["totalCount": 102, "items": [pageTrack("Song"), pageTrack("Last song")]]]]])
            let http = YouTubeHTTP { request in
                await recorder.record(request)
                let bytes = request.url?.host == "open.spotify.com" ? Data(firstPage.utf8) : lastPage
                return (bytes, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let fetched = try await SpotifyPlaylistImporter(http: http).fetch("spotify:playlist:\(id)")
            let requests = await recorder.requests
            let variablesText = URLComponents(url: requests[1].url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "variables" }?.value ?? "{}"
            let variables = try YouTubeMusicParser.decode(Data(variablesText.utf8))
            check("Spotify full playlist pagination", fetched.tracks.count == 102 && fetched.tracks[100].title == "Song" && fetched.tracks.last?.title == "Last song" && variables["offset"] as? Int == 100 && fetched.warning == nil, "Pages append in order, including duplicate entries, using the raw page offset")
            check("Spotify import request separation", requests[0].value(forHTTPHeaderField: "Authorization") == nil && requests[1].url?.host == "api-partner.spotify.com" && requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-test-token" && requests.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil }, "Anonymous embed token is used only by Spotify pagination")
            let partialHTTP = YouTubeHTTP { request in
                (Data(firstPage.utf8), HTTPURLResponse(url: request.url!, statusCode: request.url?.host == "open.spotify.com" ? 200 : 403, httpVersion: nil, headerFields: nil)!)
            }
            let partial = try await SpotifyPlaylistImporter(http: partialHTTP).fetch("spotify:playlist:\(id)")
            check("Spotify partial import disclosure", partial.tracks.count == 100 && partial.warning != nil, "A refused continuation retains available songs and visibly identifies an incomplete import")

            let modelHTTP = YouTubeHTTP { request in
                if request.url?.host == "open.spotify.com" {
                    return (Data(embed.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if request.httpMethod != "POST" {
                    return (Data(#"{"INNERTUBE_CLIENT_VERSION":"1.fixture","VISITOR_DATA":"fixture"}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                let data = try Data(contentsOf: root.appendingPathComponent("innertube/search-songs.json"))
                return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let model = SpotifyImportModel(api: YouTubeMusicClient(http: modelHTTP), http: modelHTTP)
            model.input = "spotify:playlist:\(id)"; model.load()
            for _ in 0..<300 where model.loading || model.resolving { try await Task.sleep(for: .milliseconds(10)) }
            check("Spotify preview ordered matches", model.completed == 2 && model.rows.map(\.id) == [0, 1] && model.selected.count == 2 && model.rows.allSatisfy { !$0.confident && $0.match != nil }, "Concurrent searches preserve source order and visibly flag fallbacks")
            model.rows[0].included = false
            check("Spotify preview selection", model.selected.count == 1 && model.rows.count == 2, "Excluding one occurrence preserves the other duplicate")
            let slowHTTP = YouTubeHTTP { request in
                try await Task.sleep(for: .seconds(2))
                return (Data(embed.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let cancelled = SpotifyImportModel(api: YouTubeMusicClient(http: slowHTTP), http: slowHTTP)
            cancelled.input = "spotify:playlist:\(id)"; cancelled.load(); cancelled.cancel()
            try await Task.sleep(for: .milliseconds(30))
            check("Spotify cancelled import", !cancelled.loading && !cancelled.resolving && cancelled.rows.isEmpty && cancelled.error == nil, "Cancelled work cannot repopulate or report an error over the dismissed preview")
        } catch { check("Spotify import unexpected error", false, error.localizedDescription) }
        return results
    }

    private static func embedHTML(tracks: [YTObject], token: String? = nil) throws -> String {
        var state: YTObject = ["data": ["entity": ["name": "Fixture Playlist", "trackList": tracks]]]
        if let token { state["settings"] = ["session": ["accessToken": token]] }
        let data = try JSONSerialization.data(withJSONObject: ["props": ["pageProps": ["state": state]]])
        return "<script type='application/json' id='__NEXT_DATA__'>\n\(String(decoding: data, as: UTF8.self))\n</script>"
    }
    private static func pageTrack(_ title: String) -> YTObject {
        ["itemV2": ["data": ["name": title, "artists": ["items": [["profile": ["name": "Artist"]]]], "duration": ["totalMilliseconds": 180000]]]]
    }
}
