// Recording identity and scoring adapted from BitChord's TrackMatcher. GPL-3.0.
import Foundation

enum MusicTrackMatcher {
    struct Target: Sendable {
        var title: String
        var artist = ""
        var duration: Double? = nil
        var album: String? = nil
        var explicit: Bool? = nil
        var isVideo = false
    }
    struct Title {
        var words: [String]
        var core: String
        var versions: Set<String>
        var context: [String]
    }
    static func best(_ candidates: [Track], target: Target) -> Track? {
        let scored = candidates.enumerated().compactMap { index, track -> (Int, Track, Int)? in
            score(track, target: target).map { (index, track, $0) }
        }
        let credited = scored.filter { artistScore(target.artist, $0.1.artist) != nil }
        return (credited.isEmpty ? scored : credited).sorted { $0.2 == $1.2 ? $0.0 < $1.0 : $0.2 > $1.2 }.first?.1
    }
    static func score(_ candidate: Track, target: Target) -> Int? {
        let want = title(target.title, artist: target.artist), got = title(candidate.title, artist: candidate.artist)
        guard !want.core.isEmpty, !got.core.isEmpty else { return nil }
        let translation = ((cjk(want.core) && !filingLatin(want.core) && filingLatin(got.core)) || (cjk(got.core) && !filingLatin(got.core) && filingLatin(want.core)))
            && (foldLatin(want.context.joined()) == got.core || foldLatin(got.context.joined()) == want.core)
        guard want.core == got.core || romaji(want.core) == romaji(got.core) || translation ||
                (want.core.count > 3 && got.core.count > 3 && (want.core.contains(got.core) || got.core.contains(want.core))) else { return nil }
        let albumMarks = title(candidate.album).versions
        let versions = got.versions.union(albumMarks.intersection(noVocalTakes)).union(albumMarks.intersection(want.versions))
        guard want.versions == versions else { return nil }
        let credited = artistScore(target.artist, candidate.artist)
        let drift = target.duration.flatMap { expected in candidate.duration > 0 ? abs(expected - candidate.duration) : nil }
        if let drift, drift > 30 && !(credited != nil && drift <= 90) { return nil }
        guard let artist = credited ?? ((!target.isVideo && (drift ?? .infinity) <= 2) ? -30 : nil) else { return nil }
        if let expected = target.explicit, let actual = candidate.explicit, expected != actual { return nil }
        let duration = drift.map { $0 <= 3 ? 40 : $0 <= 30 ? 15 : 0 } ?? 0
        let album = albumKey(target.album ?? "").flatMap { expected in albumKey(candidate.album).map { $0 == expected ? 35 : 0 } } ?? 0
        let explicit = target.explicit != nil && candidate.explicit != nil ? 20 : 0
        return 100 + artist + duration + album + explicit + (Set(want.context).isDisjoint(with: got.context) ? 0 : 20)
    }
    static func title(_ raw: String, artist: String = "") -> Title {
        var text = normalize(raw), versions = Set<String>(), context: [String] = []
        func classify(_ value: String) {
            let tokens = words(value)
            guard !neutralSegments.contains(tokens.joined()) else { return }
            let marks = Set(tokens).intersection(versionWords)
            if !marks.isEmpty { versions.formUnion(marks) }
            else { for word in tokens where (word.count > 2 || cjk(word)) && !noiseWords.contains(word) && !context.contains(word) { context.append(word) } }
        }
        text = replacing(text, #"\bpart\.\s+(?!(?:\d|[ivx]+\b))[^)\]]*[)\]]?|\bpart\s+(?:esp\.?|especial)\b[^)\]]*[)\]]?"#, " ")
        for _ in 0..<3 {
            let matches = regexMatches(text, #"[(\[]([^()\[\]]*)[)\]]"#)
            for match in matches.reversed() {
                if let inner = Range(match.range(at: 1), in: text) { classify(String(text[inner])) }
                if let range = Range(match.range, in: text) { text.replaceSubrange(range, with: " ") }
            }
        }
        if let open = text.firstIndex(where: { $0 == "(" || $0 == "[" }) { classify(String(text[open...])); text = String(text[..<open]) }
        for _ in 0..<3 {
            guard let match = regexMatches(text, #"\s+[-–—|]+\s+"#).first, let range = Range(match.range, in: text) else { break }
            let head = String(text[..<range.lowerBound]), tail = String(text[range.upperBound...])
            let artistWords = Set(words(normalize(artist)))
            let headIsArtist = !artistWords.isEmpty && !words(head).isEmpty && words(head).allSatisfy { artistWords.contains($0) }
            let tailIsArtist = !artistWords.isEmpty && !words(tail).isEmpty && words(tail).allSatisfy { artistWords.contains($0) }
            if headIsArtist || (!filingLatin(head) && filingLatin(tail) && !tailIsArtist) { classify(head); text = tail }
            else { classify(tail); text = head }
        }
        text = replacing(text, #"\b(feat|ft|featuring|with)\b.*"#, " ")
        var tokens = words(text).filter { $0 != "and" }
        while tokens.count > 1, let last = tokens.last {
            if trailingNoise.contains(last) { tokens.removeLast() }
            else if trailingTakes.contains(last) { versions.insert(last); tokens.removeLast() }
            else { break }
        }
        let core = cjk(text) ? replacing(text, #"[\s\p{P}・～〜ー-]+"#, "") : foldLatin(tokens.joined())
        return Title(words: tokens, core: core, versions: versions, context: context)
    }
    static func normalize(_ value: String) -> String {
        let text = value.precomposedStringWithCompatibilityMapping.lowercased().replacingOccurrences(of: "&", with: " and ")
        return replacing(replacing(text, "[「『【〈《〔［｛]", "("), "[」』】〉》〕］｝]", ")")
    }
    static func foldLatin(_ value: String) -> String {
        value.map { character in
            let part = String(character)
            if part == "ı" { return "i" }
            return !regexMatches(part, #"^\p{Latin}"#).isEmpty ? part.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX")) : part
        }.joined()
    }
    private static func artistScore(_ wanted: String, _ got: String) -> Int? {
        let a = artists(wanted), b = artists(got)
        if a.isEmpty || b.isEmpty { return 0 }
        func contains(_ outer: [String], _ inner: [String]) -> Bool {
            guard outer.count >= inner.count else { return false }
            return (0...(outer.count - inner.count)).contains { Array(outer[$0..<($0 + inner.count)]) == inner }
        }
        guard a.contains(where: { x in b.contains { contains(x, $0) || contains($0, x) } }) else { return nil }
        return Set(a) == Set(b) ? 25 : 10
    }
    static func artists(_ value: String) -> [[String]] {
        replacing(foldLatin(normalize(value)), #"\s*(?:[,&/;·|、，×]|\band\b|\bx\b|\bvs\.?\b|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b)\s*"#, "\u{1f}")
            .components(separatedBy: "\u{1f}").map { words($0).filter { $0.count > 1 } }.filter { !$0.isEmpty }
    }
    private static func albumKey(_ value: String) -> String? {
        var text = normalize(value)
        for _ in 0..<3 { text = replacing(text, #"[(\[]([^()\[\]]*)[)\]]"#, " ") }
        let key = words(text).filter { !albumNoise.contains($0) }.joined()
        return key.isEmpty ? nil : key
    }
    private static func words(_ text: String) -> [String] { replacing(text, #"[\s.·~〜]+"#, "\u{1f}").components(separatedBy: "\u{1f}").map { replacing($0, #"[^\p{L}\p{N}]"#, "") }.filter { !$0.isEmpty } }
    private static func filingLatin(_ text: String) -> Bool { words(text).contains { !versionWords.contains($0) && !noiseWords.contains($0) && !trailingNoise.contains($0) && $0 != "and" && !regexMatches($0, "[a-z0-9]").isEmpty } }
    private static func cjk(_ value: String) -> Bool { value.unicodeScalars.contains { (0x3040...0x30ff).contains($0.value) || (0x3400...0x9fff).contains($0.value) || (0xac00...0xd7af).contains($0.value) } }
    private static func replacing(_ value: String, _ pattern: String, _ replacement: String) -> String { value.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression) }
    private static func regexMatches(_ value: String, _ pattern: String) -> [NSTextCheckingResult] { (try? NSRegularExpression(pattern: pattern))?.matches(in: value, range: NSRange(value.startIndex..., in: value)) ?? [] }

    static func romaji(_ value: String) -> String {
        let chars = value.unicodeScalars.map { (0x30a1...0x30f6).contains($0.value) ? String(UnicodeScalar($0.value - 0x60)!) : String($0) }
        var result = "", index = 0, geminate = false, vowel: Character?
        func emit(_ raw: String) {
            var text = raw
            if geminate { text = (text.hasPrefix("ch") || text.hasPrefix("ts") ? "t" : text.hasPrefix("sh") ? "s" : String(text.prefix(1))) + text; geminate = false }
            result += text; vowel = text.last { "aeiou".contains($0) }
        }
        while index < chars.count {
            let c = chars[index]
            if c == "っ" { geminate = true; index += 1; continue }
            if c == "ー" { if let vowel { result.append(vowel) }; index += 1; continue }
            if c == "ん" {
                let next = index + 1 < chars.count ? kana[chars[index + 1]]?.first : nil
                emit(next.map { "bmp".contains($0) } == true ? "m" : "n"); index += 1; continue
            }
            guard let base = kana[c] else { result += c; vowel = nil; geminate = false; index += 1; continue }
            if index + 1 < chars.count, let small = smallKana[chars[index + 1]] {
                let consonant = ["shi": "sh", "chi": "ch", "tsu": "ts", "fu": "f", "ji": "j", "zu": "z"][base] ?? String(base.dropLast())
                emit(consonant + (["sh", "ch", "j"].contains(consonant) && small.hasPrefix("y") ? String(small.dropFirst()) : small)); index += 2
            } else { emit(base); index += 1 }
        }
        return result
    }
    private static let kana: [String: String] = {
        var result: [String: String] = [:]
        for (consonant, row) in [("", "あいうえお"), ("k", "かきくけこ"), ("g", "がぎぐげご"), ("s", "さしすせそ"), ("z", "ざじずぜぞ"), ("t", "たちつてと"), ("d", "だぢづでど"), ("n", "なにぬねの"), ("h", "はひふへほ"), ("b", "ばびぶべぼ"), ("p", "ぱぴぷぺぽ"), ("m", "まみむめも"), ("r", "らりるれろ")] {
            for (letter, vowel) in zip(row, "aiueo") { result[String(letter)] = consonant + String(vowel) }
        }
        result.merge(["し":"shi", "じ":"ji", "ち":"chi", "つ":"tsu", "ぢ":"ji", "づ":"zu", "ふ":"fu", "や":"ya", "ゆ":"yu", "よ":"yo", "わ":"wa", "を":"wo", "ん":"n", "ゔ":"vu", "ぁ":"a", "ぃ":"i", "ぅ":"u", "ぇ":"e", "ぉ":"o", "ゃ":"ya", "ゅ":"yu", "ょ":"yo", "ゎ":"wa", "ゕ":"ka", "ゖ":"ke"], uniquingKeysWith: { _, new in new })
        return result
    }()
    private static let smallKana = ["ゃ":"ya", "ゅ":"yu", "ょ":"yo", "ぁ":"a", "ぃ":"i", "ぅ":"u", "ぇ":"e", "ぉ":"o"]
    // Vocabulary below is shared with the reference matcher.
    private static let versionWords: Set<String> = ["remix", "remixes", "rmx", "refix", "flip", "bootleg", "mashup", "medley", "live", "concert", "unplugged", "acoustic", "instrumental", "karaoke", "vocals", "vocal", "acapella", "acappella", "backing", "stems", "stem", "cover", "demo", "reprise", "remake", "rework", "extended", "edit", "version", "mix", "dub", "vip", "session", "sessions", "sped", "slowed", "reverb", "nightcore", "lofi", "orchestral", "symphonic", "part", "pt", "chapter", "カバー", "カラオケ", "リミックス", "ライブ", "アコースティック", "インスト", "バージョン", "歌ってみた", "踊ってみた", "弾いてみた", "翻唱", "现场", "混音", "커버", "라이브", "리믹스"]
    private static let noVocalTakes: Set<String> = ["instrumental", "karaoke", "acapella", "acappella", "backing", "stems", "stem"]
    private static let neutralSegments: Set<String> = ["albumversion", "originalversion", "originalmix", "singleversion", "radioversion", "radioedit", "stereoversion", "monoversion", "studioversion", "fullversion", "standardversion", "explicitversion", "deluxeversion", "originaltrack"]
    private static let noiseWords: Set<String> = ["official", "video", "audio", "lyrics", "lyric", "lyrical", "visualizer", "song", "songs", "full", "music", "the", "and", "from", "feat", "ft", "featuring", "with", "new", "latest", "free", "download", "remaster", "remastered", "explicit", "clean", "bonus", "track", "deluxe", "original", "album", "single", "hd", "hq", "4k", "mp3"]
    private static let trailingNoise: Set<String> = ["song", "songs", "video", "audio", "lyrics", "lyric", "lyrical", "official", "full", "hd", "hq", "4k", "mp3", "ost", "soundtrack"]
    private static let trailingTakes: Set<String> = ["instrumental", "karaoke", "acapella", "acappella", "remix", "rmx", "nightcore"]
    private static let albumNoise: Set<String> = ["album", "deluxe", "edition", "expanded", "remaster", "remastered", "version", "explicit", "clean", "bonus", "anniversary"]
}
