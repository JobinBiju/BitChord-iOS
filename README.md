# BitChord for Apple

A native SwiftUI adaptation of [BitChord](https://github.com/kushagrasinghx/BitChord) for iPhone, iPad and Mac, based on commit `21356206de5594ca0bdaf4680ca2db68a2287729`.

The port is paused. The current implementation supports native playback, YouTube Music, offline downloads, and library management. The checks and remaining differences below describe where the port stopped. Build products, local screenshots, test results and investigation material stay local. Test sources and fixtures are included in the repository.

## Implemented

- YouTube Music sign-in through an isolated WebKit session; multiple accounts and channels, with cookies stored in Keychain under a stable library identifier that survives iPhone app updates. Legacy sessions are copied without deleting their original records. The main interface no longer requires a Google Cloud project or OAuth client ID.
- Innertube Home, Explore, personalized Radio mixes, album/artist/playlist pages, continuation paging, and account library pages. Live suggestions and submitted searches use the selected YouTube Music account and channel. Search retains YouTube Music’s promoted result and separates videos into their own filter. Playing a search result starts that song and loads its YouTube Music recommendation mix.
- Full paginated YouTube likes synchronization, artist subscriptions, album/playlist saves, playlist creation, additions, occurrence-based removals, rename, delete and reordering.
- Shared collection layouts for catalog pages, local collections, and Replay. Liked Songs and playlist removals update the open page, including repeated entries. Catalog and local detail pages support edge-swipe back.
- Native AVFoundation audio with AAC/HLS client profiles, player signature/n transforms using the Zemer configuration tier, BitChord's BotGuard token flow, bounded range delivery and stream probes beyond the first MiB. Empty fragmented AAC initialization durations are normalized so AVFoundation does not count the track twice; existing app downloads are repaired when played.
- A persistent queue with manual songs, collection tracks, and recommendations shown in playback order. Jumping within a collection keeps bypassed manual songs up next. Optional queue history supports replay without disturbing the upcoming order. Shuffle off restores collection order, and selection supports bulk removal, downloads, and adding to playlists. Recent removals can be undone without restarting playback.
- Repeat, autoplay, next-track preparation, equal-power crossfade, playback speed, system media controls, and native AirPlay pickers. The sleep timer offers presets, custom durations, a countdown, an end-of-song option, and an optional fade. Playback Details shows source and audio format information when available.
- BitChord's equalizer: seven manual bands, all 16 presets, Dynamic tone pad with Broad/Focused widths, stereo balance, smooth parameter changes, automatic headroom and a linked peak limiter. Settings persist and apply to the current and prepared next track. Local files and AAC use track taps; HLS uses the new whole-mix tap on iOS/macOS 27 or later.
- Per-track volume normalization using YouTube loudness metadata, enabled by default with an iPhone/iPad speaker exception. Known levels are saved for offline playback. Each crossfade deck retains its own gain, with smooth changes, overlap headroom and final peak protection after EQ; missing metadata leaves a song unchanged.
- Separate Wi-Fi and cellular streaming quality settings. Downloads have independent quality and Wi-Fi-only settings. Download Activity shows batch progress, pending transfers, failures to retry, and completed songs. Clearing activity keeps the offline library. Interrupted transfers resume from saved bytes when the rendition, format, and length match. AVFoundation validates completed audio before it enters the library.
- Audio imports with tags and cover art, plus offline playback and cached download artwork.
- Continuous within-word lyric highlighting using LRC/TTML/rich-sync timings, with blurred inactive lines and smooth follow scrolling. Automatic chooses word timing when available and labels line-only results. A saved timing offset applies across songs and providers and is used when tapping a lyric to seek.
- Public Spotify playlist import with pagination, preferred language, recording-aware YouTube matching, duplicate preservation, per-song review and local or signed-in YouTube playlist saving. Uncertain matches and incomplete Spotify pages are explicitly identified.
- Portable JSON backup and restore in Settings, compatible with the original Android settings and Replay format. Supported playback, appearance and audio settings restore together; unported preferences and imported listening records survive future exports. Accounts, audio files, local playlists and the current queue remain on the device. Library Replay records active listening and shows weekly, monthly, yearly and lifetime song, artist and album rankings. Imported Android history contributes to the same charts. Annual stories, poster sharing and genre enrichment remain pending.
- BitChord's vector mark, artwork shelves, shimmer loading, a compact detail toolbar, an artwork-backed player and generated Mac/iOS app icons. On current iOS, native Liquid Glass tabs and a system mini-player accessory replace the custom blur panels. Now Playing covers the entire display and uses an interactive system zoom transition back to the mini player. Portrait and landscape players size artwork around their controls without an outer scroll view; a compact drag handle replaces the circular header controls, while the favorite star and song menu sit beside the title. Lyrics use a compact artwork/title header, with controls fading during uninterrupted playback and returning on interaction. Volume and progress bars retain native adjustment behavior without visible thumbs. Artwork animates from 73% scale while paused to full size while playing without shifting the controls, respecting Reduce Motion. Player artwork requests Retina-sized images with original-image/offline fallbacks. Radio grid cards use their assigned column width for square covers and wrapped text, avoiding overlap on narrow screens. Desktop navigation keeps Search and Settings in the sidebar without duplicate header buttons; compact layouts retain Settings in the header.
- A Mac player based on the supplied iPad Music reference: floating glass mini player, full-window expanded player, artwork and controls beside lyrics on wide windows, favorite star and song menu beside the title, AirPlay at bottom left, lyrics and queue at bottom right.

The phone's regular Liquid Glass surfaces use the system's Clear/Tinted preference and accessibility adaptations, without an app-defined glass tint or opacity. The default theme follows the system; the player also respects the explicit Light/Dark app choices. Save Playlist uses a native glass capsule. Apple documents the [system glass appearance](https://developer.apple.com/videos/play/wwdc2026/102/), [tab accessory](https://developer.apple.com/documentation/swiftui/view/tabviewbottomaccessory(isenabled:content:)), and [interactive presentation transition](https://developer.apple.com/videos/play/wwdc2024/10145/). Older deployment targets retain material-based controls; the native zoom transition requires iOS 18 or later.

Earlier signed Mac builds verified live guest Home and Explore feeds, native AAC playback and seeking, downloaded AAC playback, and retention of the selected account after a rebuild. The Spotify preview loaded and matched 50 songs from a public playlist. The iPhone account was confirmed by an opt-in read-only device check. Signed mutations and Spotify playlist saving still need live verification. The WebKit probe requires a runtime that can launch the WebKit content process.

## Build

Run these commands from the repository root with Xcode and its command-line tools installed. `xcodegen` is needed only to regenerate the checked-in Xcode project from `project.yml`.

```sh
bash scripts/build-mac.sh
xcodegen generate
xcodebuild -project BitChord.xcodeproj -scheme BitChord \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build/parity-ios CODE_SIGNING_ALLOWED=NO build
```

The Mac bundle is `build/BitChord.app`, with executable and display name **BitChord**. The Xcode targets are `BitChord` (iOS), `BitChordMac` (macOS), and `BitChordScreenshots` (UI tests). Existing bundle IDs are retained so updates preserve app data and Keychain access. Fresh installations use `Application Support/BitChord`; existing libraries continue to use their previous directory. The Mac script now signs with `Apple Development` by default so rebuilds retain the same Keychain identity; `BITCHORD_SIGNING_IDENTITY` can select a specific certificate. In environments that cannot access the signing Keychain, build the `BitChordMac` scheme in Xcode. An explicitly disposable preview can use `BITCHORD_SIGNING_IDENTITY=-`, but ad-hoc builds must not be used for a persistent signed-in account. For iPhone, open `BitChord.xcodeproj`, choose the ordinary `BitChord` scheme and your signing team. The separate CarPlay scheme still needs Apple's entitlement and is not hardware-verified. The ordinary iPhone build does not include the CarPlay audio entitlement; its existing car screen is the system Now Playing interface. System artwork now requests up to 1536px from supported image CDNs, advertises the actual decoded pixel bounds, and supplies display-sized images. Original URLs and downloaded covers remain fallbacks. The updated normal build was installed and launched on the physical iPhone; its appearance on the car display has not yet been rechecked.

## Checks

```sh
bash scripts/check-parity.sh
.build/parity-probe Tests/Fixtures/BitChord .build/parity-core-summary.json --core
```

The source at `e62c362` passed **218/218** parity checks and a generic iOS simulator build. Checks cover search and recommendation ordering, account isolation, library mutations, occurrence-based queue edits, shuffle restoration, lyrics timing, download resume and network policy, backup and Replay compatibility, DSP, and AVFoundation audio format reporting with real WAV and AAC fixtures. The separate core probe exercises native playback and persistence. For an Xcode-built app, append `--resources /path/to/BitChord.app/Contents/Resources` to the core-check command.

The Mac native file-picker flow passed export, restore cancellation, confirmed preference restoration, and invalid-file rejection in an isolated library. Replay cards, period totals, chart navigation, and playback passed in the Mac fixture app. The iPhone backup file-picker flow still needs verification.

Physical iPhone 17 checks on iOS 27.0.1 passed **8/8** tests, followed by **2/2** targeted layout/account checks. These cover native full-screen collapse, portrait/landscape fit, long titles, partial-word highlighting, lyric seeking, real streaming/background playback, EQ processing, saved queue/playlists and Light/Dark/System appearance. Ordinary tests use isolated libraries; the opt-in account check only reads the normal account screen. The test-only scheme changes were restored and the normal app was installed/launched. The later knob-free player and immersive-lyrics update also passed **2/2** targeted checks on the physical iPhone: 73% paused artwork scale with fixed control positions, native volume tracking to mute, controls remaining visible during a seven-second adjustment, immersive lyrics/reveal, long-title portrait/landscape fit and lyric seeking. `scripts/capture-iphone.sh` writes local result bundles and screenshots under the ignored `shots/` directory.

The last confirmed normal iPhone install was `5325439`. The search-to-recommendation UI test passed in the simulator. Changes after that install, including the new queue controls, sleep timer, download manager, and Playback Details, still need hands-on device checks. Wi-Fi-to-cellular download handoff was checked with simulated connection changes and intercepted requests. Native CarPlay and the latest display artwork behavior still need vehicle verification.

An optional `--web-runtime` probe checks signature exports and script network isolation. It requires an environment where WebKit can launch its content process; it has not passed under this shell sandbox.

The optional `--audio-tap` probe checks actual decoded samples inside AVPlayer and, when combined with `--core`, both current and crossfaded decks. It has not passed in this restricted shell: the callback receives no samples, and an independent plain AVAssetReader check also fails without an audio mix. The deterministic PCM measurements pass. Live playback in the native Mac app also reaches the DSP, confirmed by its status after supported PCM frames are processed; this is separate from the shell limitation. Apple's [HLS update](https://developer.apple.com/streaming/Whats-new-HLS.pdf) describes the newer streaming tap API.

For an explicitly offline visual preview:

```sh
build/BitChord.app/Contents/MacOS/BitChord \
  --fixture-catalog "$PWD/Tests/Fixtures/BitChord" \
  --screenshot "$PWD/.build/preview-home.png"
```

Add `--screen search --query Radiohead`, `--screen explore`, `--screen player`, `--screen youtube`, or `--width 390 --height 844`. Fixture mode makes no catalog requests and uses artwork placeholders. It is never enabled in normal use. `--ui-screenshots` likewise uses an isolated library, fixture catalog and explicit local test audio. Adding `--ui-live-network` keeps the isolated library while exercising real catalog and stream requests.

## Remaining differences

Open work includes pinned playlists, OS-managed background transfers, the original NewPipe/EJS fallback, Opus/SABR, Automix, additional lyrics providers, private Spotify library access, scrobbling, Discord presence, Listen Together, module sources, network music libraries, annual Replay stories, poster sharing, genre enrichment, and Google Drive backup sync. Android-only integrations require Apple equivalents and platform verification.

The original GPL-3.0 license is preserved in [LICENSE](LICENSE). See [CREDITS.md](CREDITS.md) for source provenance. No commercial recordings or account credentials are bundled.
