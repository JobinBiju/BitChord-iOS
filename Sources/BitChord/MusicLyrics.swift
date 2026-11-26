// Lyrics formats/provider order adapted from BitChord. GPL-3.0.
import Foundation
import Combine
import SwiftUI

struct LyricWord: Codable, Sendable { var start: Double; var end: Double?; var text: String }
struct MusicLyricLine: Identifiable, Codable, Sendable {
    var id: Int
    var start: Double
    var end: Double?
    var text: String
    var words: [LyricWord] = []
}
struct MusicLyrics: Codable, Sendable {
    var provider: String
    var lines: [MusicLyricLine]
    var synchronized = true
    var wordSynchronized: Bool { lines.contains { $0.words.contains { ($0.end ?? $0.start) > $0.start } } }
}

enum LyricsOffset {
    static let range = -5_000...5_000
    static let step = 100

    static func clamped(_ milliseconds: Int) -> Int {
        min(range.upperBound, max(range.lowerBound, milliseconds))
    }

    static func lyricTime(at position: Double, offsetMs: Int) -> Double {
        max(0, position - Double(offsetMs) / 1_000)
    }

    static func seekTime(for lineTime: Double, offsetMs: Int) -> Double {
        max(0, lineTime + Double(offsetMs) / 1_000)
    }
}
enum LyricsParser {
    static func time(_ value: String) -> Double? {
        if value.hasSuffix("ms") { return Double(value.dropLast(2)).map { $0 / 1000 } }
        if value.hasSuffix("s") { return Double(value.dropLast()) }
        let parts = value.split(separator: ":")
        guard !parts.isEmpty, parts.allSatisfy({ Double($0) != nil }) else { return nil }
        return parts.reduce(0) { $0 * 60 + Double($1)! }
    }
    static func lrc(_ input: String) -> [MusicLyricLine] {
        let source = input.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
        guard let stamp = try? NSRegularExpression(pattern: #"\[(\d+:\d{2}(?:[.:]\d{1,3})?)\]"#),
              let wordStamp = try? NSRegularExpression(pattern: #"<(\d+:\d{2}(?:\.\d{1,3})?)>"#) else { return [] }
        var result: [MusicLyricLine] = []
        var offset = 0.0
        if let match = source.range(of: #"\[offset:[+-]?\d+\]"#, options: .regularExpression) {
            offset = (Double(source[match].dropFirst(8).dropLast()) ?? 0) / 1000
        }
        for line in source.components(separatedBy: .newlines) {
            let range = NSRange(line.startIndex..., in: line)
            let matches = stamp.matches(in: line, range: range)
            guard let last = matches.last, let bodyRange = Range(NSRange(location: NSMaxRange(last.range), length: range.length - NSMaxRange(last.range)), in: line) else { continue }
            let body = String(line[bodyRange])
            let wordMatches = wordStamp.matches(in: body, range: NSRange(body.startIndex..., in: body))
            var words: [LyricWord] = []
            for (index, match) in wordMatches.enumerated() {
                guard let timeRange = Range(match.range(at: 1), in: body), let start = time(String(body[timeRange])) else { continue }
                let end = index + 1 < wordMatches.count ? wordMatches[index + 1].range.location : (body as NSString).length
                let text = (body as NSString).substring(with: NSRange(location: NSMaxRange(match.range), length: end - NSMaxRange(match.range)))
                if !text.isEmpty { words.append(LyricWord(start: start + offset, text: text)) }
            }
            let text = wordStamp.stringByReplacingMatches(in: body, range: NSRange(body.startIndex..., in: body), withTemplate: "").trimmingCharacters(in: .whitespacesAndNewlines)
            for match in matches {
                guard let timeRange = Range(match.range(at: 1), in: line) else { continue }
                let raw = String(line[timeRange])
                let pieces = raw.split(separator: ":")
                let normalized = pieces.count == 3 ? "\(pieces[0]):\(pieces[1]).\(pieces[2])" : raw
                guard let start = time(normalized) else { continue }
                result.append(MusicLyricLine(id: result.count, start: start + offset, text: text, words: words))
            }
        }
        return finish(result)
    }
    static func finish(_ lines: [MusicLyricLine]) -> [MusicLyricLine] {
        var result = lines.sorted { $0.start < $1.start }
        for index in result.indices {
            result[index].id = index
            if result[index].end == nil, index + 1 < result.count { result[index].end = result[index + 1].start }
            for word in result[index].words.indices where result[index].words[word].end == nil {
                result[index].words[word].end = word + 1 < result[index].words.count ? result[index].words[word + 1].start : result[index].end
            }
        }
        return result
    }
    static func ttml(_ text: String) -> [MusicLyricLine] {
        guard let data = text.data(using: .utf8) else { return [] }
        let parser = XMLParser(data: data)
        let delegate = TTMLReader()
        parser.delegate = delegate; parser.shouldResolveExternalEntities = false
        guard parser.parse() else { return [] }
        return finish(delegate.lines)
    }

    /// Providers wrap TTML/LRC in different envelopes. Keep the timing payload
    /// intact instead of flattening it to line-only lyrics on the way in.
    static func provider(_ value: Any, depth: Int = 0) -> [MusicLyricLine] {
        guard depth < 8 else { return [] }
        if let text = value as? String {
            if let data = text.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) {
                return provider(json, depth: depth + 1)
            }
            let xml = text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            return xml.contains("<tt") ? ttml(xml) : lrc(text)
        }
        if let rows = value as? [YTObject], rows.first?["ts"] != nil { return richSync(rows) }
        if let object = value as? YTObject {
            if let rows = object["lyrics"] as? [YTObject], rows.first?["time"] != nil { return lyricsPlus(rows) }
            var fallback: [MusicLyricLine] = []
            for key in ["ttml", "ttmlContent", "richSyncLyrics", "syncedLyrics", "lyrics", "lrc", "content", "text", "data", "result", "response"] {
                guard let nested = object[key] else { continue }
                let lines = provider(nested, depth: depth + 1)
                if lines.contains(where: { !$0.words.isEmpty }) { return lines }
                if fallback.isEmpty { fallback = lines }
            }
            return fallback
        }
        return []
    }

    static func richSync(_ rows: [YTObject]) -> [MusicLyricLine] {
        finish(rows.compactMap { row in
            guard let start = row["ts"] as? Double, start.isFinite else { return nil }
            let end = row["te"] as? Double
            let runs = row["l"] as? [YTObject] ?? []
            let words = runs.enumerated().compactMap { index, run -> LyricWord? in
                guard let text = run["c"] as? String, let offset = run["o"] as? Double else { return nil }
                let next = index + 1 < runs.count ? (runs[index + 1]["o"] as? Double).map { start + $0 } : end
                return LyricWord(start: start + offset, end: next, text: text)
            }
            let text = row["x"] as? String ?? words.map(\.text).joined()
            guard !text.isEmpty else { return nil }
            return MusicLyricLine(id: 0, start: start, end: end, text: text, words: words)
        })
    }

    static func lyricsPlus(_ rows: [YTObject]) -> [MusicLyricLine] {
        finish(rows.compactMap { row in
            guard let time = (row["time"] as? NSNumber)?.doubleValue, time.isFinite else { return nil }
            let words = (row["syllabus"] as? [YTObject] ?? []).compactMap { run -> LyricWord? in
                guard let text = run["text"] as? String, let start = (run["time"] as? NSNumber)?.doubleValue else { return nil }
                let duration = (run["duration"] as? NSNumber)?.doubleValue ?? 0
                return LyricWord(start: start / 1000, end: duration > 0 ? (start + duration) / 1000 : nil, text: text)
            }
            let text = row["text"] as? String ?? words.map(\.text).joined(separator: " ")
            guard !text.isEmpty else { return nil }
            let duration = (row["duration"] as? NSNumber)?.doubleValue ?? 0
            return MusicLyricLine(id: 0, start: time / 1000, end: duration > 0 ? (time + duration) / 1000 : nil, text: text, words: words)
        })
    }
    private final class TTMLReader: NSObject, XMLParserDelegate {
        var lines: [MusicLyricLine] = []
        var line: MusicLyricLine?
        var word: LyricWord?
        var spans: [Bool] = []
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
            if name == "p", let begin = attributes["begin"].flatMap(LyricsParser.time) {
                line = MusicLyricLine(id: lines.count, start: begin, end: attributes["end"].flatMap(LyricsParser.time), text: "")
            }
            if name == "span", line != nil {
                let timed = attributes["begin"].flatMap(LyricsParser.time)
                spans.append(timed != nil)
                if let timed { word = LyricWord(start: timed, end: attributes["end"].flatMap(LyricsParser.time), text: "") }
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            line?.text += string
            if word != nil { word?.text += string }
            else if let index = line?.words.indices.last { line?.words[index].text += string }
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
            if name == "span", spans.popLast() == true {
                if let word, !word.text.isEmpty { line?.words.append(word) }
                word = nil
            }
            if name == "p", var line {
                line.text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                lines.append(line); self.line = nil; word = nil; spans = []
            }
        }
    }
}

actor LyricsClient {
    static let providers = ["Automatic", "BiniLyrics", "BetterLyrics", "BetterLyrics Portato", "LyricsPlus", "SimpMusic", "LRCLIB"]
    private let http: YouTubeHTTP
    private var cache: [String: MusicLyrics] = [:]
    init(http: YouTubeHTTP = .live()) { self.http = http }

    func lyrics(for track: Track, provider: String = "Automatic") async throws -> MusicLyrics? {
        let key = "\(track.id):\(Int(track.duration)):\(provider)"
        if let cached = cache[key] { return cached }
        let sources = provider == "Automatic" ? Array(Self.providers.dropFirst()) : [provider]
        // A quick line-only result must not hide real word timings returned by
        // another source. Probe concurrently, then retain the provider order.
        let candidates = await withTaskGroup(of: (Int, MusicLyrics?).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask { (index, try? await self.fetch(track, provider: source)) }
            }
            var results: [(Int, MusicLyrics)] = []
            for await (index, value) in group {
                if let value, !value.lines.isEmpty { results.append((index, value)) }
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
        try Task.checkCancellation()
        let selected = Self.preferred(candidates)
        if let selected { cache[key] = selected }
        return selected
    }

    nonisolated static func preferred(_ candidates: [MusicLyrics]) -> MusicLyrics? {
        candidates.first(where: \.wordSynchronized) ?? candidates.first(where: { !$0.lines.isEmpty })
    }

    nonisolated static func searchTitle(_ title: String) -> String {
        let patterns = [
            #"\s*[\(\[]\s*(feat|ft|featuring|with)\b[^)\]]*[)\]]"#,
            #"\s+(feat|ft|featuring)\.?\s+.*$"#,
            #"\s*[\(\[]\s*(official\s*)?(music\s*)?(video|audio|visuali[sz]er|lyrics?\s*video|lyrics?|m\/?v|hd|hq|4k|full\s*song)\s*[)\]]"#
        ]
        var value = title
        for pattern in patterns { value = value.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive]) }
        value = value.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? title : value
    }

    private func get(_ address: String, query: [URLQueryItem] = []) async throws -> Any? {
        var components = URLComponents(string: address)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!, timeoutInterval: 8)
        request.setValue("BitChord Apple (https://github.com/kushagrasinghx/BitChord)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await http.send(request)
        guard response.statusCode == 200, data.count < 4_000_000 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) ?? String(data: data, encoding: .utf8)
    }

    private func fetch(_ track: Track, provider: String) async throws -> MusicLyrics? {
        let title = Self.searchTitle(track.title)
        let artist = track.artist.replacingOccurrences(of: #" - Topic$"#, with: "", options: .regularExpression)
        if provider == "BiniLyrics" {
            let query = [URLQueryItem(name: "track", value: track.title), .init(name: "artist", value: artist), .init(name: "duration", value: String(Int(track.duration)))]
            guard let json = try await get("https://lyrics-api.binimum.org/", query: query) as? YTObject,
                  let results = json["results"] as? [YTObject] else { return nil }
            for result in results {
                if let duration = (result["duration"] as? NSNumber)?.doubleValue, track.duration > 0, abs(duration - track.duration) > 5 { continue }
                guard let address = result["lyricsUrl"] as? String, let url = URL(string: address), url.scheme == "https",
                      let value = try await get(address) else { continue }
                let lines = LyricsParser.provider(value)
                if !lines.isEmpty { return MusicLyrics(provider: provider, lines: lines) }
            }
        } else if provider == "BetterLyrics" || provider == "BetterLyrics Portato" {
            let query = [URLQueryItem(name: "s", value: title), .init(name: "a", value: artist), .init(name: "d", value: String(Int(track.duration))), .init(name: "al", value: track.album)]
            let endpoint = provider == "BetterLyrics" ? "getLyrics" : "qq/getLyrics"
            if let value = try await get("https://lyrics-api.boidu.dev/\(endpoint)", query: query) {
                return MusicLyrics(provider: provider, lines: LyricsParser.provider(value))
            }
        } else if provider == "LyricsPlus" {
            let query = [URLQueryItem(name: "title", value: title), .init(name: "artist", value: artist), .init(name: "duration", value: String(Int(track.duration))), .init(name: "album", value: track.album)]
            return await withTaskGroup(of: MusicLyrics?.self) { group in
                for host in ["https://lyricsplus.prjktla.my.id", "https://lyricsplus.binimum.org"] {
                    group.addTask {
                        guard let value = try? await self.get("\(host)/v2/lyrics/get", query: query) else { return nil }
                        return MusicLyrics(provider: provider, lines: LyricsParser.provider(value))
                    }
                }
                var candidates: [MusicLyrics] = []
                for await result in group { if let result { candidates.append(result) } }
                return Self.preferred(candidates)
            }
        } else if provider == "SimpMusic", let id = track.videoID {
            guard let json = try await get("https://api-lyrics.simpmusic.org/v1/\(id)") as? YTObject,
                  json["success"] as? Bool == true else { return nil }
            let candidates = (json["data"] as? [YTObject] ?? []).filter { track.duration <= 0 || abs(($0["duration"] as? Double ?? 0) - track.duration) <= 10 }
                .sorted { abs(($0["duration"] as? Double ?? 0) - track.duration) < abs(($1["duration"] as? Double ?? 0) - track.duration) }
            return Self.preferred(candidates.map { MusicLyrics(provider: provider, lines: LyricsParser.provider($0)) })
        } else if provider == "LRCLIB" {
            var query = [URLQueryItem(name: "track_name", value: title), .init(name: "artist_name", value: artist)]
            if track.duration > 0 { query.append(.init(name: "duration", value: String(Int(track.duration)))) }
            if let exact = try await get("https://lrclib.net/api/get", query: query) as? YTObject,
               let text = exact["syncedLyrics"] as? String, !text.isEmpty { return MusicLyrics(provider: provider, lines: LyricsParser.lrc(text)) }
            let search = try await get("https://lrclib.net/api/search", query: Array(query.prefix(2))) as? [YTObject] ?? []
            let matches = search.filter { ($0["syncedLyrics"] as? String)?.isEmpty == false && (track.duration <= 0 || abs(($0["duration"] as? Double ?? 0) - track.duration) <= 15) }
            if let match = matches.min(by: { abs(($0["duration"] as? Double ?? 0) - track.duration) < abs(($1["duration"] as? Double ?? 0) - track.duration) }), let text = match["syncedLyrics"] as? String {
                return MusicLyrics(provider: provider, lines: LyricsParser.lrc(text))
            }
        }
        return nil
    }
}

/// Pure timing/layout inputs shared by rendering and regression checks. A line
/// without word timings stays line-synced; no guessed singing times are added.
enum LyricSweep {
    struct Segment: Hashable { var id: Int; var text: String; var start: Double; var end: Double }
    static func fraction(at time: Double, start: Double, end: Double) -> Double {
        guard time.isFinite, start.isFinite, end.isFinite else { return 0 }
        guard end > start else { return time >= start ? 1 : 0 }
        return min(1, max(0, (time - start) / (end - start)))
    }
    static func segments(_ line: MusicLyricLine) -> [Segment] {
        var result: [Segment] = []
        var cursor = line.text.startIndex
        var previousEnd = line.start
        for word in line.words {
            let token = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty, let range = line.text.range(of: token, range: cursor..<line.text.endIndex) else { continue }
            if cursor < range.lowerBound {
                result.append(Segment(id: result.count, text: String(line.text[cursor..<range.lowerBound]), start: previousEnd, end: word.start))
            }
            let end = max(word.start, word.end ?? line.end ?? word.start)
            result.append(Segment(id: result.count, text: String(line.text[range]), start: word.start, end: end))
            previousEnd = end; cursor = range.upperBound
        }
        guard !result.isEmpty else { return [] }
        if cursor < line.text.endIndex {
            result.append(Segment(id: result.count, text: String(line.text[cursor...]), start: previousEnd, end: previousEnd))
        }
        return result
    }
}

@available(iOS 18.0, macOS 15.0, *)
private struct LyricTiming: TextAttribute { var segment: LyricSweep.Segment }

@available(iOS 18.0, macOS 15.0, *)
private struct LyricSweepRenderer: TextRenderer {
    var time: Double
    var reduceMotion: Bool
    var displayPadding: EdgeInsets { EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        // A word can wrap into several runs. Advance across their combined
        // width, preserving SwiftUI's shaping, ligatures and script direction.
        var widths: [Int: CGFloat] = [:]
        for line in layout {
            for run in line {
                if let timing = run[LyricTiming.self] { widths[timing.segment.id, default: 0] += run.typographicBounds.rect.width }
            }
        }
        var consumed: [Int: CGFloat] = [:]
        for line in layout {
            for run in line {
                var base = context; base.opacity *= 0.32; base.draw(run)
                guard let timing = run[LyricTiming.self] else { continue }
                let segment = timing.segment
                let rect = run.typographicBounds.rect
                let total = widths[segment.id, default: rect.width]
                let progress = LyricSweep.fraction(at: time, start: segment.start, end: segment.end)
                let revealed = min(rect.width, max(0, total * progress - consumed[segment.id, default: 0]))
                consumed[segment.id, default: 0] += rect.width
                guard revealed > 0 else { continue }
                var sung = context
                let rightToLeft = run.layoutDirection == .rightToLeft
                let edge = rightToLeft ? rect.maxX - revealed : rect.minX + revealed
                // A small alpha feather makes the light flow through a glyph
                // rather than replacing the entire word at its start time.
                if revealed < rect.width {
                    sung.clipToLayer { mask in
                        let from = CGPoint(x: edge + (rightToLeft ? 2 : -2), y: 0)
                        let to = CGPoint(x: edge + (rightToLeft ? -2 : 2), y: 0)
                        mask.fill(Path(rect.insetBy(dx: -6, dy: -6)), with: .linearGradient(Gradient(colors: [.white, .clear]), startPoint: from, endPoint: to))
                    }
                }
                if !reduceMotion, segment.end - segment.start > 0.6, progress < 1 {
                    sung.addFilter(.shadow(color: .primary.opacity(0.3 * sin(progress * .pi)), radius: 4))
                }
                sung.draw(run)
            }
        }
    }
}

private struct SungLyricText: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let line: MusicLyricLine
    let active: Bool
    let offsetMs: Int
    @ViewBuilder var body: some View {
        if #available(iOS 18.0, macOS 15.0, *), active, !line.words.isEmpty {
            TimelineView(.animation(minimumInterval: reduceMotion ? 1.0 / 15 : 1.0 / 60, paused: !store.isPlaying)) { _ in
                let segments = LyricSweep.segments(line)
                segments.reduce(Text("")) { text, segment in
                    text + Text(verbatim: segment.text).customAttribute(LyricTiming(segment: segment))
                }.textRenderer(LyricSweepRenderer(
                    time: LyricsOffset.lyricTime(at: store.lyricPlaybackTime, offsetMs: offsetMs),
                    reduceMotion: reduceMotion
                ))
            }
        } else {
            Text(verbatim: line.text.isEmpty ? "♪" : line.text).opacity(active ? 1 : 0.35)
        }
    }
}

struct MusicLyricsView: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var largeType = false
    var compactOptions = false
    var onTiming: () -> Void
    var onInteraction: () -> Void = {}
    var onAvailabilityChange: (Bool) -> Void = { _ in }
    @ViewState private var lyrics: MusicLyrics?
    @ViewState private var loading = false
    @ViewState private var error: String?
    @ViewState private var provider = "Automatic"
    @ViewState private var following = true
    @ViewState private var resumeTask: Task<Void, Never>?
    private var active: Int? {
        let time = LyricsOffset.lyricTime(at: store.position, offsetMs: store.lyricsOffsetMs)
        return lyrics?.lines.last(where: { $0.start <= time })?.id
    }
    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geometry in
                if loading {
                    VStack(alignment: .leading, spacing: 30) {
                        ForEach(0..<4) { index in
                            ShimmerBlock().frame(width: geometry.size.width * (index.isMultiple(of: 2) ? 0.85 : 0.65), height: 26)
                        }
                        Spacer(minLength: 0)
                    }.padding(.top, 30).accessibilityLabel("Finding lyrics")
                } else if let lyrics, !lyrics.lines.isEmpty {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 22) {
                                ForEach(lyrics.lines) { line in
                                    Button {
                                        onInteraction()
                                        following = true
                                        store.seek(LyricsOffset.seekTime(for: line.start, offsetMs: store.lyricsOffsetMs))
                                    } label: {
                                        SungLyricText(line: line, active: active == line.id, offsetMs: store.lyricsOffsetMs)
                                            .font(.system(size: largeType ? (geometry.size.width < 400 ? 32 : 42) : (geometry.size.width < 320 ? 28 : 32), weight: .bold))
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.vertical, 5)
                                            .blur(radius: reduceMotion || active == line.id ? 0 : min(3.5, 1.7 + Double(abs(line.id - (active ?? 0))) * 0.45))
                                    }.buttonStyle(.plain).id(line.id)
                                        .accessibilityLabel(line.text.isEmpty ? "Instrumental" : line.text)
                                        .accessibilityIdentifier("lyric-line-\(line.id)")
                                        .accessibilityValue(active == line.id ? "Current line" : "")
                                }
                            }.padding(.horizontal, 8)
                                .padding(.top, geometry.size.height * 0.24)
                                .padding(.bottom, geometry.size.height * 0.65)
                        }.scrollIndicators(.hidden)
                            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08), .init(color: .black, location: 0.9), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                            .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in
                                if following { onInteraction() }
                                following = false; resumeTask?.cancel()
                            }.onEnded { _ in
                                onInteraction()
                                resumeTask = Task { @MainActor in
                                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                                    following = true
                                }
                            })
                            .simultaneousGesture(TapGesture().onEnded { onInteraction() })
                            .onAppear { proxy.scrollTo(active, anchor: UnitPoint(x: 0.5, y: 0.3)) }
                            .onChange(of: geometry.size.height) { _, _ in
                                if following { proxy.scrollTo(active, anchor: UnitPoint(x: 0.5, y: 0.3)) }
                            }
                            .onChange(of: active) { _, id in
                                if following { withAnimation(reduceMotion ? nil : .smooth(duration: 0.45)) { proxy.scrollTo(id, anchor: UnitPoint(x: 0.5, y: 0.3)) } }
                            }
                            .onChange(of: following) { _, follow in
                                if follow { withAnimation(reduceMotion ? nil : .smooth(duration: 0.45)) { proxy.scrollTo(active, anchor: UnitPoint(x: 0.5, y: 0.3)) } }
                            }
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "quote.bubble").font(.title2)
                        Text("Lyrics unavailable").font(.headline)
                        Text(error ?? "No synchronized lyrics were found for this recording.").font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    }.frame(width: geometry.size.width, height: geometry.size.height)
                }
            }.overlay(alignment: .bottomTrailing) {
                if compactOptions {
                    Menu {
                        Text(lyrics.map { "Lyrics · \($0.provider)" } ?? "Lyrics · \(provider)")
                        if let lyrics, !lyrics.wordSynchronized { Text("Line timing") }
                        Picker("Lyrics provider", selection: $provider) {
                            ForEach(LyricsClient.providers, id: \.self) { Text($0) }
                        }
                        Divider()
                        Button("Lyrics timing", action: onTiming)
                    } label: {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 18)).frame(width: 40, height: 40)
                            .background(.regularMaterial, in: Circle())
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("Lyrics options").padding(4)
                }
            }
            if !compactOptions {
            HStack(spacing: 12) {
                Menu {
                    Picker("Lyrics provider", selection: $provider) {
                        ForEach(LyricsClient.providers, id: \.self) { Text($0) }
                    }
                } label: {
                    Text(lyrics.map { "Lyrics · \($0.provider)" } ?? "Lyrics · \(provider)").lineLimit(1)
                }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Lyrics provider")
                if let lyrics, !lyrics.wordSynchronized { Text("Line timing").foregroundStyle(.tertiary) }
                Spacer(minLength: 0)
                Button(action: onTiming) { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.plain).accessibilityLabel("Lyrics timing")
            }.font(.system(size: 10)).foregroundStyle(.secondary).frame(height: 26)
            }
        }.task(id: "\(store.current.id):\(provider)") {
            var track = store.current
            track.duration = store.duration > 1 ? store.duration : track.duration
            lyrics = nil; loading = true; error = nil; following = true
            onAvailabilityChange(false)
            do {
                let result = try await store.lyricsClient.lyrics(for: track, provider: provider)
                try Task.checkCancellation()
                lyrics = result; loading = false
                onAvailabilityChange(result?.lines.isEmpty == false)
            } catch is CancellationError { }
            catch { self.error = error.localizedDescription; loading = false }
        }.onDisappear { resumeTask?.cancel(); onAvailabilityChange(false) }
            .onChange(of: provider) { _, _ in onInteraction() }
    }
}

struct LyricsTimingSheet: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Offset", value: offsetLabel)
                    HStack {
                        Button("Earlier", systemImage: "minus.circle") {
                            store.setLyricsOffset(store.lyricsOffsetMs - LyricsOffset.step)
                        }
                        .disabled(store.lyricsOffsetMs == LyricsOffset.range.lowerBound)
                        Slider(value: Binding(
                            get: { Double(store.lyricsOffsetMs) },
                            set: { store.setLyricsOffset(Int($0)) }
                        ), in: Double(LyricsOffset.range.lowerBound)...Double(LyricsOffset.range.upperBound),
                           step: Double(LyricsOffset.step))
                        .accessibilityLabel("Lyrics offset")
                        .accessibilityValue(offsetLabel)
                        Button("Later", systemImage: "plus.circle") {
                            store.setLyricsOffset(store.lyricsOffsetMs + LyricsOffset.step)
                        }
                        .disabled(store.lyricsOffsetMs == LyricsOffset.range.upperBound)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    Button("Reset timing") { store.setLyricsOffset(0) }
                        .disabled(store.lyricsOffsetMs == 0)
                } footer: {
                    Text("Adjusts synchronized lyrics for all songs.")
                }
            }
            .navigationTitle("Lyrics timing")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(width: 440, height: 280)
        #endif
    }

    private var offsetLabel: String {
        let seconds = Double(store.lyricsOffsetMs) / 1_000
        if seconds == 0 { return "0.0 s" }
        let magnitude = abs(seconds).formatted(.number.precision(.fractionLength(1)))
        return "\(magnitude) s \(seconds < 0 ? "earlier" : "later")"
    }
}
