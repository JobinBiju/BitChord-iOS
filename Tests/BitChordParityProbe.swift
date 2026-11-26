import Foundation
import AVFoundation
import AppKit

actor RequestRecorder {
    var requests: [URLRequest] = []
    func record(_ request: URLRequest) { requests.append(request) }
}

@main struct BitChordParityProbe {
    @MainActor static func main() async {
        let root = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Tests/Fixtures/BitChord")
        var checks: [CoreChecks.Step] = []
        func check(_ name: String, _ passed: Bool, _ detail: String) {
            checks.append(.init(step: name, passed: passed, detail: detail))
            print("\(passed ? "PASS" : "FAIL") \(name): \(detail)")
        }
        func fixture(_ name: String) throws -> YTObject { try YouTubeMusicParser.decode(Data(contentsOf: root.appendingPathComponent("innertube/\(name).json"))) }
        do {
            let configJSON: YTObject = ["schemaVersion": 1, "players": ["1234abcd": ["sig": "sig(1,2,INPUT)", "nClass": "NN", "sts": 12345, "aliases": ["abcd1234"]]]]
            let configs = try YouTubePlayerConfig.parse(configJSON)
            check("player config aliases", configs.count == 2 && configs["abcd1234"]?.timestamp == 12345, "Validated player configuration and its alias resolve identically")
            let unsafeConfig: YTObject = ["schemaVersion": 1, "players": ["1234abcd": ["sig": "evil();sig(1,2,INPUT)", "nClass": "NN", "sts": 12345]]]
            check("player config injection rejected", try YouTubePlayerConfig.parse(unsafeConfig).isEmpty, "Remote expression must be a single bounded signature function call")
            var duplicateConfig = configJSON
            duplicateConfig["players"] = ["1234abcd": ["sig": "sig(1,2,INPUT)", "nClass": "NN", "sts": 12345, "aliases": ["1234abcd"]]]
            do { _ = try YouTubePlayerConfig.parse(duplicateConfig); check("ambiguous player aliases", false, "Collision accepted") }
            catch { check("ambiguous player aliases", true, "Whole table rejected on hash collision") }
            let challengeValues: [Any] = ["message", [NSNull(), "window.fixture = true"], NSNull(), "hash", "program", "FixtureVM", NSNull(), "state"]
            let plainChallenge = try JSONSerialization.data(withJSONObject: [challengeValues])
            let encodedChallenge = try JSONSerialization.data(withJSONObject: challengeValues).map { $0 &- 97 }
            let wrappedChallenge = try JSONSerialization.data(withJSONObject: [NSNull(), Data(encodedChallenge).base64EncodedString()])
            let plain = try YouTubeChallengeParser.challenge(plainChallenge)
            let decoded = try YouTubeChallengeParser.challenge(wrappedChallenge)
            check("challenge encoding", plain["program"] as? String == "program" && decoded["globalName"] as? String == "FixtureVM", "Plain and scrambled BotGuard envelopes decode to the same program")
            let integrity = try YouTubeChallengeParser.integrity(Data(#"["AAECAw",3600]"#.utf8))
            check("integrity lifetime", integrity.0 == Data([0,1,2,3]) && integrity.1 == 3600, "URL-safe unpadded token and expiry decoded")
            if CommandLine.arguments.contains("--web-runtime") {
                _ = NSApplication.shared
                let script = "var _yt_player={};(function(g){function sig(a,b,input){return input.split('').reverse().join('');}g.NN=function(url){this.get=function(){return 'transformed_n';};};})(_yt_player);"
                let runtime = MusicScriptRuntime()
                try await runtime.load(script: configs["1234abcd"]!.instrument(script))
                let transformed = try await runtime.call("return [bitchordSignature(input),bitchordN('original')];", arguments: ["input":"abcd"]) as? [String]
                check("WebKit signature execution", transformed == ["dcba","transformed_n"], "Exports execute inside the player closure in an isolated web process")
                let blocked = try await runtime.call("try { await fetch('https://example.com'); return false; } catch (_) { return true; }") as? Bool
                check("script network isolation", blocked == true, "Player JavaScript cannot issue network requests")
                runtime.close()
            }
            for (name, count, first) in [("search-songs",20,"Let Down"),("browse-album",12,"Airbag"),("browse-playlist",17,"Subterranean Homesick Alien - Radiohead 432hz"),("next-radio",50,"")] {
                let page = YouTubeMusicParser.page(try fixture(name))
                check(name, page.tracks.count == count && (first.isEmpty || page.tracks.first?.title == first), "\(page.tracks.count) tracks; first=\(page.tracks.first?.title ?? "nil")")
                if name == "browse-album" {
                    check("album metadata", page.title == "OK Computer" && page.tracks.allSatisfy { $0.artist == "Radiohead" && $0.album == "OK Computer" && $0.duration > 0 }, "title=\(page.title); artist=\(page.tracks.first?.artist ?? "nil"); duration=\(page.tracks.first?.duration ?? 0)")
                }
            }
            let albums = YouTubeMusicParser.page(try fixture("search-albums"))
            check("album search navigation", albums.items.count == 20 && albums.items.allSatisfy { $0.browseID != nil && $0.track == nil }, "\(albums.items.count) browsable albums")
            let home = YouTubeMusicParser.page(try fixture("browse-home"))
            let explore = YouTubeMusicParser.page(try fixture("browse-explore"))
            let artist = YouTubeMusicParser.page(try fixture("browse-artist"))
            check("home/explore/artist shelves", home.shelves.count == 2 && explore.shelves.count == 5 && artist.shelves.count == 7, "shelves \(home.shelves.count)/\(explore.shelves.count)/\(artist.shelves.count)")
            var playlist = try fixture("browse-playlist")
            check("playlist creator comes from header", YouTubeMusicParser.page(playlist).creator == "masha",
                  "The playlist owner is read from the header avatar stack separately from song counts and year")
            let rows = YTJSON.renderers(playlist, named: "musicResponsiveListItemRenderer")
            let duplicate = ["musicResponsiveListItemRenderer": rows[0]]
            playlist = ["contents": ["musicPlaylistShelfRenderer": ["contents": [duplicate, duplicate]]], "suggestions": ["musicShelfRenderer": ["contents": [["musicResponsiveListItemRenderer": rows[1]]]]]]
            let scoped = YouTubeMusicParser.page(playlist)
            check("playlist occurrence and suggestion scope", scoped.tracks.count == 2 && scoped.tracks[0].id == scoped.tracks[1].id, "Duplicate occurrences retained; suggestion excluded")
            let continuation: YTObject = ["continuationItemRenderer": ["continuationEndpoint": ["commandExecutorCommand": ["commands": [["continuationCommand": ["token": "next-page"]]]]]]]
            check("nested continuation", YouTubeMusicParser.continuation(continuation) == "next-page", "Command executor continuation supported")
            let releaseHeader: YTObject = ["buttons": [
                ["musicPlayButtonRenderer": ["playNavigationEndpoint": ["watchPlaylistEndpoint": ["playlistId": "OLAKalbum"]]]],
                ["toggleButtonRenderer": ["defaultIcon": ["iconType": "BOOKMARK_BORDER"], "isToggled": true]]
            ]]
            let libraryState = YouTubeMusicParser.libraryState(releaseHeader)
            check("release save identity", libraryState?.playlistID == "OLAKalbum" && libraryState?.saved == true, "Album saves use the header's backing playlist, not its MPRE browse ID or a recommended album")
            let subscriptionPage = YouTubeMusicParser.page(["header": ["musicImmersiveHeaderRenderer": ["title": ["simpleText": "Artist"], "subscriptionButton2": ["subscribeButtonRenderer": ["channelId": "UCartist", "subscribed": true]]]]])
            check("artist subscription state", subscriptionPage.subscription?.channelID == "UCartist" && subscriptionPage.subscription?.subscribed == true, "Artist channel and subscription come from its header control")
            let mergedLikes = YouTubeMusicStore.applyingLikes(["new": true, "removed": false], to: ["existing", "removed"])
            check("likes refresh overlay", mergedLikes == ["existing", "new"], "A stale server refresh cannot undo a successful like or unlike")
            let sourceOrder = ["first-copy", "middle", "second-copy", "last"]
            let desiredOrder = ["last", "second-copy", "middle", "first-copy"]
            let moves = try MusicPlaylistOrder.moves(from: sourceOrder, to: desiredOrder)
            var serverOrder = sourceOrder
            for move in moves {
                serverOrder.removeAll { $0 == move.entryID }
                let destination = move.before.flatMap { serverOrder.firstIndex(of: $0) } ?? serverOrder.count
                serverOrder.insert(move.entryID, at: destination)
            }
            check("playlist reorder server replay", serverOrder == desiredOrder, "Distinct occurrences survive applying the same commands YouTube receives")
            do { _ = try MusicPlaylistOrder.moves(from: ["a", "a"], to: ["a", "a"]); check("playlist ambiguous identity rejected", false, "Accepted duplicate entry IDs") }
            catch { check("playlist ambiguous identity rejected", true, "Entry IDs must distinguish every playlist occurrence") }

            let raw = try Data(contentsOf: root.appendingPathComponent("lyrics/lrclib-get.json"))
            let lyricJSON = try JSONSerialization.jsonObject(with: raw) as? YTObject ?? [:]
            let lines = LyricsParser.lrc(lyricJSON["syncedLyrics"] as? String ?? "")
            check("LRCLIB fixture", lines.count > 15 && lines.map(\.start) == lines.map(\.start).sorted(), "\(lines.count) ordered timed lines")
            let ttml = try String(contentsOf: root.appendingPathComponent("lyrics/lrc-red-document.ttml"), encoding: .utf8)
            let ttmlLines = LyricsParser.ttml(ttml)
            check("TTML fixture", ttmlLines.count > 15 && ttmlLines.contains { !$0.words.isEmpty }, "\(ttmlLines.count) lines; \(ttmlLines.reduce(0) { $0 + $1.words.count }) timed words")
            let repeated = LyricsParser.lrc("[offset:-500]\n[00:01.00][00:04.50]hello\n[00:10:25]world")
            check("LRC offset and repeated stamps", repeated.map(\.start) == [0.5,4,9.75] && repeated[0].end == 4, "Milliseconds, offset, duplicate stamps, line endings")
            let words = LyricsParser.lrc("[00:01.00]<00:01.00>Hello <00:01.80>world\n[00:04.00]Next")
            check("word timing", words.first?.words.count == 2 && words.first?.words.last?.end == 4 && words.first?.text == "Hello world", "Word boundaries end at next word or line")

            let cookie = HTTPCookie(properties: [.name:"SAPISID", .value:"fixture-secret", .domain:".youtube.com", .path:"/", .secure:"TRUE"])!
            let session = YouTubeMusicSession(id:"fixture",name:"Fixture",cookies:[YouTubeCookie(cookie)],authUser:"2",pageID:"channel-id",dataSyncID:"delegated-user",visitorData:"visitor",clientVersion:"1.fixture")
            let recorder = RequestRecorder()
            let http = YouTubeHTTP { request in
                await recorder.record(request)
                return (Data("{}".utf8), HTTPURLResponse(url:request.url!, statusCode:200, httpVersion:nil, headerFields:nil)!)
            }
            let client = YouTubeMusicClient(http:http)
            await client.setSession(session)
            _ = try await client.post("browse", body:["browseId":"VLLM"])
            try await client.removeTrack(Track(id:"yt:test",title:"Test",artist:"",album:"",duration:1,artwork:0,videoID:"test",playlistEntryID:"occurrence-2"), from:"VLplaylist")
            _ = try await client.search("test", filter:.songs)
            let requests = await recorder.requests
            let signed = requests[0]
            let signedBody = try JSONSerialization.jsonObject(with:signed.httpBody!) as? YTObject ?? [:]
            check("signed brand account context", signed.value(forHTTPHeaderField:"Authorization")?.hasPrefix("SAPISIDHASH ") == true && signed.value(forHTTPHeaderField:"X-Goog-PageId") == "channel-id" && signed.value(forHTTPHeaderField:"X-Goog-AuthUser") == "2" && YTJSON.object(signedBody,"context","user")["onBehalfOfUser"] as? String == "delegated-user", "Cookie signature and selected account/channel are preserved")
            let edit = try JSONSerialization.jsonObject(with:requests[1].httpBody!) as? YTObject ?? [:]
            let action = (edit["actions"] as? [YTObject])?.first
            check("playlist mutation identity", edit["playlistId"] as? String == "playlist" && action?["setVideoId"] as? String == "occurrence-2", "Remove targets playlist occurrence rather than all duplicates")
            check("public search privacy", requests[2].value(forHTTPHeaderField:"Cookie") == nil && requests[2].value(forHTTPHeaderField:"Authorization") == nil, "Public search does not send account cookies")
            try await client.subscribe("UCartist", subscribed: true)
            try await client.moveTrack("occurrence-2", before: "occurrence-1", in: "VLplaylist")
            let mutationRequests = await recorder.requests
            let subscriptionBody = try JSONSerialization.jsonObject(with: mutationRequests[3].httpBody!) as? YTObject ?? [:]
            let moveBody = try JSONSerialization.jsonObject(with: mutationRequests[4].httpBody!) as? YTObject ?? [:]
            let moveAction = (moveBody["actions"] as? [YTObject])?.first
            check("subscribe and move requests", subscriptionBody["channelIds"] as? [String] == ["UCartist"] && mutationRequests[3].url?.path.hasSuffix("subscription/subscribe") == true && moveAction?["movedSetVideoIdSuccessor"] as? String == "occurrence-1", "Artist subscription and playlist move retain their correct API targets")
            await client.setSession(nil)
            do { try await client.rate("test",liked:true); check("guest mutation rejected",false,"Accepted without account") }
            catch { check("guest mutation rejected",true,"No mutation request sent without an account") }

            let stream = ResolvedAudio(videoID:"test",url:URL(string:"https://r1.googlevideo.com/videoplayback")!,headers:[:],mimeType:"audio/mp4",bitrate:128000,length:100,expires:.distantFuture,client:"fixture")
            for (status, start, range, expected) in [(206,Int64(10),"bytes 10-19/100",true),(206,Int64(10),"bytes 0-9/100",false),(200,Int64(10),"",false),(200,Int64(0),"",true)] {
                let http = YouTubeHTTP { request in (Data(repeating:7,count:10),HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:nil,headerFields:["Content-Range":range])!) }
                var passed = false
                do { let data = try await YouTubeResourceLoader.fetch(stream:stream,start:start,end:start+9,http:http); passed = data.count == 10 }
                catch { }
                check("range \(status) at \(start) \(range)",passed == expected,"Range response acceptance=\(passed)")
            }
            check("media URL boundary", !YouTubeStreamResolver.validMediaURL(URL(string:"https://googlevideo.com.evil.invalid/audio")!) && !YouTubeStreamResolver.validMediaURL(URL(string:"http://r1.googlevideo.com/audio")!),"Only HTTPS service media hosts accepted")
            let formats: YTObject = ["streamingData":["adaptiveFormats":[["mimeType":"audio/mp4", "url":stream.url.absoluteString, "bitrate":256000],["mimeType":"audio/mp4","url":stream.url.absoluteString,"bitrate":128000],["mimeType":"video/mp4","url":stream.url.absoluteString,"bitrate":100000]]]]
            let selected = YouTubeStreamResolver.audioFormats(formats,videoID:"test",headers:[:],client:"fixture",maxBitrate:160000)
            check("audio quality selection",selected.map(\.bitrate) == [128000,256000],"Audio-only formats prioritized within selected quality")
            var queue = PlaybackQueue()
            let songs = YouTubeMusicParser.page(try fixture("search-songs")).tracks
            queue.start([songs[0],songs[1],songs[0]],at:2)
            let occurrence = queue.entries[2].id
            queue.move(from:2,to:0)
            check("queue move identity",queue.current?.id == songs[0].id && queue.entries[queue.index].id == occurrence && queue.index == 0,"Moving a duplicate preserves the playing occurrence")
            queue.start(Array(songs.prefix(4)))
            queue.appendRecommendations([songs[4], songs[5]])
            queue.append(songs[0])
            queue.append(songs[6])
            queue.append(songs[7], next: true)
            let expected = [.manual, .manual, .manual, .context, .context, .context, .recommendation, .recommendation] as [QueueTier]
            check("manual queue priority", queue.upcoming.map(\.tier) == expected &&
                  queue.upcoming.prefix(3).map(\.track.id) == [songs[7].id, songs[0].id, songs[6].id],
                  "Play Next goes first, and Add to Queue follows earlier manual entries before context and recommendations")
            let fixed = queue.upcoming.filter { $0.tier != .context }
            queue.shuffleUpcoming()
            check("queue shuffle preserves manual and recommendation order",
                  queue.upcoming.map(\.tier) == expected && queue.upcoming.filter { $0.tier != .context } == fixed,
                  "Shuffle changes only entries from the active collection")
            let groupedMove = queue.moveUpcoming(from: 3, to: 1)
            let crossGroupMove = queue.moveUpcoming(from: 4, to: 1)
            let promotion = queue.upcoming.last!
            queue.moveToPlayNext(promotion.id)
            check("queue edits preserve occurrence identity and section order",
                  groupedMove && !crossGroupMove && queue.upcoming.first?.id == promotion.id && queue.upcoming.first?.tier == .manual,
                  "A drag stays within its section, while Play Next promotes the existing occurrence")
            let snapshot = LibrarySnapshot(queueTracks: queue.entries.map(\.track), queueTiers: queue.entries.map(\.tier), queueIndex: 1)
            let restored = try JSONDecoder().decode(LibrarySnapshot.self, from: JSONEncoder().encode(snapshot))
            var restoredQueue = PlaybackQueue()
            restoredQueue.start(restored.queueTracks ?? [], at: restored.queueIndex ?? 0, tiers: restored.queueTiers)
            let matches = restoredQueue.entries.map(\.tier) == queue.entries.map(\.tier) && restoredQueue.index == 1
            restoredQueue.start(restored.queueTracks ?? [], tiers: nil)
            check("queue sections survive relaunch and legacy queues still open",
                  matches && restoredQueue.entries.allSatisfy { $0.tier == .context },
                  "New snapshots preserve each occurrence's tier and old snapshots retain their playback order")
            var timeline = PlaybackQueue()
            timeline.start([songs[0], songs[1], songs[1], songs[3], songs[4], songs[5], songs[6], songs[7]],
                           at: 1, tiers: [.context, .context, .manual, .manual, .context, .context, .recommendation, .recommendation])
            let entries = timeline.entries
            var jumped = timeline
            let choseContext = jumped.select(entries[5].id)
            check("jumping within a collection keeps bypassed manual songs upcoming",
                  choseContext && jumped.entries[jumped.index].id == entries[5].id &&
                  jumped.history.map(\.id) == [entries[0].id, entries[1].id, entries[4].id] &&
                  jumped.upcoming.map(\.id) == [entries[2].id, entries[3].id, entries[6].id, entries[7].id],
                  "Selecting a later collection entry moves the manually queued occurrences behind it")
            jumped = timeline
            let choseManual = jumped.select(entries[3].id)
            check("jumping within manual queue consumes earlier manual entries",
                  choseManual && jumped.entries[jumped.index].id == entries[3].id &&
                  jumped.entries.map(\.id) == [0, 1, 3, 4, 5, 6, 7].map { entries[$0].id },
                  "Selecting a manual entry skips earlier manual rows and preserves the collection")
            jumped = timeline
            let choseRecommendation = jumped.select(entries[6].id)
            check("selecting a recommendation switches playback context",
                  choseRecommendation && jumped.entries[jumped.index].tier == .context &&
                  jumped.entries.map(\.id) == [0, 1, 6, 2, 3, 7].map { entries[$0].id },
                  "Promotes the chosen occurrence, retains manually queued tracks, and drops the old collection")
            jumped = timeline
            jumped.start(timeline.entries.map(\.track), at: 3, tiers: timeline.entries.map(\.tier))
            let prior = jumped.entries
            let replayed = jumped.replayHistory(prior[1].id)
            check("queue history replay preserves upcoming playback order",
                  replayed && jumped.index == 3 && jumped.entries.map(\.id) == [0, 2, 3, 1, 4, 5, 6, 7].map { prior[$0].id } &&
                  !jumped.replayHistory(prior[7].id),
                  "Replaying a history occurrence moves only that entry to the playhead")
            let historyBackup = BitChordBackup.export(LibrarySnapshot(showQueueHistory: true))
            check("queue history visibility uses the portable setting",
                  historyBackup.settings["show_queue_history"]?.boolean == true &&
                  historyBackup.restoring(into: LibrarySnapshot()).showQueueHistory == true,
                  "The optional history view remains enabled after restoring a backup")
            var shuffled = PlaybackQueue()
            shuffled.start([songs[0], songs[1], songs[2], songs[1], songs[4], songs[5]],
                           at: 3, shuffled: true)
            let playing = shuffled.entries[0]
            check("starting shuffled keeps the entire collection",
                  playing.contextOrder == 3 && shuffled.index == 0 &&
                  Set(shuffled.upcoming.compactMap(\.contextOrder)) == [0, 1, 2, 4, 5],
                  "The chosen duplicate leads and songs on both sides remain eligible")
            let removed = shuffled.upcoming.first { $0.contextOrder == 2 }!
            shuffled.remove(removed.id)
            shuffled.append(songs[6], next: true)
            shuffled.appendRecommendations([songs[7]])
            let manual = shuffled.upcoming.first!
            let recommendation = shuffled.upcoming.last!
            shuffled.restoreContextOrder()
            check("shuffle off restores collection distance around the same occurrence",
                  shuffled.entries[shuffled.index].id == playing.id &&
                  shuffled.history.compactMap(\.contextOrder) == [0, 1] &&
                  shuffled.upcoming.compactMap(\.contextOrder) == [4, 5] &&
                  shuffled.upcoming.first?.id == manual.id && shuffled.upcoming.last?.id == recommendation.id &&
                  !shuffled.entries.contains { $0.id == removed.id },
                  "Restoring preserves manual edits and follows the original source order without adding removed rows")
            shuffled.shuffleUpcoming(keepingNext: true)
            shuffled.restoreContextOrder(keepingNext: true)
            check("shuffle toggle preserves an imminent next song",
                  shuffled.upcoming.first?.id == manual.id && shuffled.entries[shuffled.index].id == playing.id,
                  "The current occurrence and its armed successor remain in place")
            shuffled.start(Array(songs.prefix(6)), at: 3, shuffled: true)
            let persisted = LibrarySnapshot(queueTracks: shuffled.entries.map(\.track),
                                            queueTiers: shuffled.entries.map(\.tier),
                                            queueContextOrder: shuffled.entries.map(\.contextOrder), queueIndex: shuffled.index)
            let reopened = try JSONDecoder().decode(LibrarySnapshot.self, from: JSONEncoder().encode(persisted))
            shuffled.start(reopened.queueTracks ?? [], at: reopened.queueIndex ?? 0, tiers: reopened.queueTiers,
                           contextOrder: reopened.queueContextOrder)
            shuffled.restoreContextOrder()
            check("shuffle order survives a relaunch",
                  shuffled.index == 3 && shuffled.entries.map(\.contextOrder) == (0...5).map(Optional.some),
                  "Persisted occurrence positions reconstruct the collection even after a shuffled start")
            var edited = PlaybackQueue()
            edited.start([songs[0], songs[1], songs[0], songs[0], songs[2]], at: 2)
            let beforeRemoval = edited.entries
            edited.remove([beforeRemoval[0].id, beforeRemoval[2].id, beforeRemoval[4].id])
            check("bulk queue removal preserves the current occurrence",
                  edited.index == 1 && edited.entries.map(\.id) == [1, 2, 3].map { beforeRemoval[$0].id },
                  "Removing selected history and future rows never removes the current song or an unselected duplicate")
        } catch { check("unexpected error", false, error.localizedDescription) }
        for result in await SpotifyImportChecks.run(root: root) {
            check(result.step, result.passed, result.detail)
        }
        for result in EqualizerChecks.run() { check(result.step, result.passed, result.detail) }
        for result in LoudnessChecks.run() { check(result.step, result.passed, result.detail) }
        for result in await FragmentedAudioChecks.run(root: root) { check(result.step, result.passed, result.detail) }
        for result in await PlayerRegressionChecks.run() { check(result.step, result.passed, result.detail) }
        for result in await MusicMutationChecks.run(root: root) { check(result.step, result.passed, result.detail) }
        for result in await MusicSearchChecks.run(root: root) { check(result.step, result.passed, result.detail) }
        for result in await BackupChecks.run() { check(result.step, result.passed, result.detail) }
        for result in ReplayChecks.run(root: root) { check(result.step, result.passed, result.detail) }
        if CommandLine.arguments.contains("--audio-tap") {
            for result in await EqualizerChecks.nativeTap(directory: URL(fileURLWithPath: ".build")) { check(result.step, result.passed, result.detail) }
        }
        if CommandLine.arguments.contains("--core") {
            let args = CommandLine.arguments
            let resourcesPath = args.firstIndex(of: "--resources").flatMap { index in
                args.indices.contains(index + 1) ? args[index + 1] : nil
            } ?? "build/BitChord.app/Contents/Resources"
            let resources = URL(fileURLWithPath: resourcesPath)
            let passed = await CoreChecks.run(output: URL(fileURLWithPath: ".build/parity-core-checks.json"), resources: resources)
            check("native playback and persistence suite", passed, "See parity-core-checks.json for measured media-clock results")
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        let output = URL(fileURLWithPath:CommandLine.arguments.dropFirst(2).first ?? ".build/parity-checks.json")
        try? encoder.encode(CoreChecks.Report(steps:checks)).write(to:output,options:.atomic)
        print("\(checks.filter(\.passed).count)/\(checks.count) parity checks passed")
        exit(checks.allSatisfy(\.passed) ? 0 : 1)
    }
}
