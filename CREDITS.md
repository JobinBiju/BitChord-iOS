# Source and license

This Apple port adapts the user's local BitChord source at commit `21356206de5594ca0bdaf4680ca2db68a2287729`, dated 2026-11-21. It is distributed under the original GPL-3.0 license in `LICENSE`.

Reference project: https://github.com/kushagrasinghx/BitChord

Native adaptations include:

- `auth/YtMusicLoginScreen.kt`, account/session handling and `data/innertube/Innertube.kt`: embedded sign-in, channel identity, signed requests and catalog/library operations.
- `data/YtMusicRepository.kt`, `InnertubeParser.kt`: search filters, feeds, response parsing, playlist occurrences and mutations.
- `StreamResolver.kt`, `InnerTubeXResolver.kt`, `web/docs/youtube-playback.md`: stream profiles, probing and failover. The complete Kotlin extractor is not bundled.
- `data/innertube/potoken/PoTokenPage.kt`, `PoTokenWebView.kt`, `PoTokenGenerator.kt`, `JavaScriptUtil.kt`: BotGuard challenge and token protocol. The script is ported in `YouTubeChallengeScript.swift`; BitChord credits BgUtils (MIT) for this protocol.
- Zemer's GPL-3.0 player-config tier: https://github.com/ZemerTeam/zemer-cipher — configuration validation, signature call injection and n-transform URL class. The app fetches the same public configuration source that BitChord uses. The full Android library is not included.
- Lyrics providers and LRC/TTML behavior from BitChord's lyrics implementations.
- `playback/EqualizerCurve.kt`, `EqualizerPreset.kt`, `EqualizerProcessor.kt` and `PeakLimiter.kt`: seven manual bands, tone pad, balance, ten fixed filter slots, smooth parameter changes, partial headroom compensation and linked limiting. Native PCM processing uses Apple's audio tap; the signal checks adapt the original equalizer regressions.
- `playback/LoudnessProcessor.kt`, `PlaybackService.loudnessGainMb` and `CrossfadeController.kt`: per-track metadata normalization, -15/+3 dB limits, 40 ms gain and blend glides, 80 ms linked peak-limiter release, speaker bypass and equal-power overlap headroom. Signal regressions follow the original loudness tests; known YouTube levels are also persisted for Apple offline playback.
- `data/spotify/SpotifyImporter.kt`, `SpotifyLibrary.kt` and `data/sources/TrackMatcher.kt`: public Spotify playlist extraction, pagination, recording matching and language preferences. Matching checks adapt the original Kotlin and web regression cases.
- `data/stats/Backup.kt`, its stored listening bucket models and `AppSettings.exportPrefs/importPrefs`: compatible typed-preference JSON backup and restore, listening record preservation and credential/device-file exclusions. Native query history and app volume use an optional Apple extension that Android ignores.
- `sharedUi/.../ui/theme/Theme.kt`, navigation/player components and `composeResources/drawable/ic_logo.xml`: colors, layout guidance and original vector mark.
- `web/app` response fixtures, copied under `Tests/Fixtures/BitChord`; capture provenance is retained in `provenance.json`.

The eight bundled 36-second synthesized instrumentals and the legacy vector art were created for the initial native foundation. They are now used by explicit test mode and audio checks; the normal app starts with the listener's library instead of a demo catalog. Commercial tracks are not bundled. No account cookies or tokens are included in fixtures or application resources.

- `data/stats/ListeningRecorder.kt`, `ListeningStats.kt` and `ui/replay/ReplayModel.kt`/`ReplayScreen.kt`: wall-time listening samples, play thresholds, portable monthly buckets, period charts, release folding, Library cards and listening habits. The Apple implementation retains imported unknown fields and uses native navigation and sharing. Annual stories and Last.fm genre enrichment remain unported.
