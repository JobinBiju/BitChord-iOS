import SwiftUI
import AVKit
import MediaPlayer

/// Let UIKit own the interactive presentation, including cancelled drags and
/// Reduce Motion. A sheet's large detent still stops below the status bar.
struct PlayerPresentation: ViewModifier {
    @EnvironmentObject private var store: MusicStore
    @Binding var isPresented: Bool
    let namespace: Namespace.ID
    func body(content: Content) -> some View {
        #if os(iOS)
        content.fullScreenCover(isPresented: $isPresented) {
            if #available(iOS 18.0, *) {
                PlayerPage().environmentObject(store)
                    .navigationTransition(.zoom(sourceID: "now-playing", in: namespace))
            } else {
                PlayerPage().environmentObject(store)
            }
        }
        #else
        content.allowsHitTesting(!isPresented).accessibilityHidden(isPresented)
            .overlay {
                if isPresented {
                    DesktopNowPlaying { isPresented = false }.environmentObject(store)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .zIndex(10)
                }
            }
            .animation(.spring(response: 0.45, dampingFraction: 0.9), value: isPresented)
        #endif
    }
}

struct PlayerTransitionSource: ViewModifier {
    let namespace: Namespace.ID
    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            content.matchedTransitionSource(id: "now-playing", in: namespace)
        } else { content }
        #else
        content
        #endif
    }
}

#if os(iOS)
@available(iOS 26.0, *)
struct NativeMiniPlayer: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let namespace: Namespace.ID
    var body: some View {
        // The tab accessory supplies the Liquid Glass surface. Adding our own
        // material here would hide its system-controlled Clear/Tinted setting.
        CompactPlayer(showsBackground: false, inline: placement == .inline)
            .modifier(PlayerTransitionSource(namespace: namespace))
    }
}
#endif

private struct LegacyPlayerDismissal: ViewModifier {
    let dismiss: () -> Void
    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) { content }
        else {
            content.gesture(DragGesture(minimumDistance: 20).onEnded { value in
                if value.translation.height > 80 && value.translation.height > abs(value.translation.width) { dismiss() }
            })
        }
        #else
        content
        #endif
    }
}

struct Transport: View {
    @EnvironmentObject private var store: MusicStore
    var large = false
    var compact = false
    var musicStyle = false
    var body: some View {
        HStack(spacing: large ? (compact ? 18 : 24) : 12) {
            if !musicStyle { SymbolButton(symbol: "shuffle", label: store.shuffleEnabled ? "Turn shuffle off" : "Shuffle upcoming songs", size: large ? 20 : 14, color: store.shuffleEnabled ? .bitChord : .quiet) { store.toggleShuffle() } }
            if musicStyle { Spacer(minLength: 0) }
            SymbolButton(symbol: "backward.fill", label: "Previous song", size: large ? 28 : 19) { store.previous() }
            if musicStyle { Spacer(minLength: 0) }
            Button { store.togglePlayback() } label: {
                ZStack {
                    if store.isBuffering { ProgressView().controlSize(.small) }
                    else { Image(systemName: store.isPlaying ? "pause.fill" : "play.fill").font(.system(size: musicStyle ? 40 : large ? 32 : 21, weight: .semibold)).offset(x: store.isPlaying ? 0 : 2) }
                }.frame(width: large ? 64 : 40, height: large ? (compact ? 52 : 64) : 40)
                    .foregroundStyle(Color.ink)
            }.buttonStyle(.plain).accessibilityLabel(store.isPlaying || store.isBuffering ? "Pause" : "Play")
            if musicStyle { Spacer(minLength: 0) }
            SymbolButton(symbol: "forward.fill", label: "Next song", size: large ? 28 : 19) { store.next() }
            if musicStyle { Spacer(minLength: 0) }
            if !musicStyle { SymbolButton(symbol: store.queue.repeatMode.symbol, label: "Repeat: \(store.queue.repeatMode.rawValue)", size: large ? 20 : 14, color: store.queue.repeatMode == .off ? .quiet : .bitChord) { store.queue.repeatMode = store.queue.repeatMode.next } }
        }
    }
}

/// A native adjustable slider supplies tracking, keyboard and VoiceOver behavior;
/// SwiftUI draws the continuous bar without a knob on either Apple platform.
private struct PlayerBarSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    let label: String
    var onEditingChanged: (Bool) -> Void = { _ in }
    @ViewState private var editing = false
    private var fraction: Double {
        guard value.isFinite, range.upperBound > range.lowerBound else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.18)).frame(height: editing ? 9 : 6)
                Capsule().fill(.primary.opacity(0.6)).frame(width: geometry.size.width * fraction, height: editing ? 9 : 6)
                NativePlayerSlider(value: $value, range: range, label: label, editing: $editing)
            }.frame(height: 44).animation(.easeOut(duration: 0.16), value: editing)
        }.frame(height: 44)
            .onChange(of: editing) { _, value in onEditingChanged(value) }
    }
}

#if os(iOS)
private struct NativePlayerSlider: UIViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String
    @Binding var editing: Bool
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> BarSlider {
        let slider = BarSlider()
        let blank = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
        for state in [UIControl.State.normal, .highlighted, .disabled] { slider.setThumbImage(blank, for: state) }
        slider.minimumTrackTintColor = .clear; slider.maximumTrackTintColor = .clear
        slider.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.began), for: .editingDidBegin)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.ended), for: .editingDidEnd)
        return slider
    }
    func updateUIView(_ slider: BarSlider, context: Context) {
        context.coordinator.parent = self
        slider.minimumValue = Float(range.lowerBound); slider.maximumValue = Float(range.upperBound)
        if !slider.isTracking { slider.value = Float(value.isFinite ? value : range.lowerBound) }
        slider.accessibilityLabel = label
    }
    final class Coordinator: NSObject {
        var parent: NativePlayerSlider
        init(_ parent: NativePlayerSlider) { self.parent = parent }
        @objc func changed(_ slider: UISlider) { parent.value = Double(slider.value) }
        @objc func began() { parent.editing = true }
        @objc func ended() { parent.editing = false }
    }
    final class BarSlider: UISlider {
        override func trackRect(forBounds bounds: CGRect) -> CGRect {
            CGRect(x: bounds.minX, y: bounds.midY - 3, width: bounds.width, height: 6)
        }
        override func thumbRect(forBounds bounds: CGRect, trackRect rect: CGRect, value: Float) -> CGRect {
            let fraction = CGFloat((value - minimumValue) / max(Float.ulpOfOne, maximumValue - minimumValue))
            return CGRect(x: rect.minX + rect.width * fraction - 0.5, y: bounds.midY - 0.5, width: 1, height: 1)
        }
        private func move(_ touch: UITouch) {
            let fraction = min(1, max(0, touch.location(in: self).x / max(1, bounds.width)))
            value = minimumValue + Float(fraction) * (maximumValue - minimumValue)
            sendActions(for: .valueChanged)
        }
        override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            sendActions(for: .editingDidBegin); move(touch); return true
        }
        override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool { move(touch); return true }
        override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
            if let touch { move(touch) }; sendActions(for: .editingDidEnd)
        }
        override func cancelTracking(with event: UIEvent?) { sendActions(for: .editingDidEnd) }
    }
}
#else
private struct NativePlayerSlider: NSViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String
    @Binding var editing: Bool
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider()
        slider.cell = BarSliderCell()
        slider.isContinuous = true; slider.target = context.coordinator; slider.action = #selector(Coordinator.changed(_:))
        return slider
    }
    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.parent = self
        slider.minValue = range.lowerBound; slider.maxValue = range.upperBound
        slider.doubleValue = value.isFinite ? value : range.lowerBound
        slider.setAccessibilityLabel(label)
    }
    final class Coordinator: NSObject {
        var parent: NativePlayerSlider
        init(_ parent: NativePlayerSlider) { self.parent = parent }
        @objc func changed(_ slider: NSSlider) { parent.value = slider.doubleValue }
    }
    final class BarSliderCell: NSSliderCell {
        override func drawBar(inside rect: NSRect, flipped: Bool) { }
        override func drawKnob(_ knobRect: NSRect) { }
    }
}
#endif

private struct PlayerVolumeControl: View {
    @EnvironmentObject private var store: MusicStore
    var onEditingChanged: (Bool) -> Void = { _ in }
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "speaker.fill").font(.system(size: 14)).foregroundStyle(.secondary).accessibilityHidden(true)
            #if os(iOS)
            if store.usesSystemVolume {
                SystemPlayerVolume(onEditingChanged: onEditingChanged).frame(height: 44)
            } else {
                PlayerBarSlider(value: $store.volume, label: "Volume", onEditingChanged: onEditingChanged)
            }
            #else
            PlayerBarSlider(value: $store.volume, label: "Volume", onEditingChanged: onEditingChanged)
            #endif
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 16)).foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}

#if os(iOS)
/// MPVolumeView keeps this slider in sync with the hardware buttons and Control
/// Center. Its public appearance APIs preserve the requested knob-free bar.
private struct SystemPlayerVolume: UIViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    var onEditingChanged: (Bool) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onEditingChanged) }
    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        let volume = MPVolumeView()
        volume.showsRouteButton = false
        volume.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(volume)
        NSLayoutConstraint.activate([
            volume.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            volume.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            volume.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            volume.heightAnchor.constraint(equalToConstant: 32)
        ])
        let blank = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
        for state in [UIControl.State.normal, .highlighted, .disabled] {
            volume.setVolumeThumbImage(blank, for: state)
        }
        context.coordinator.volume = volume
        context.coordinator.connectTracking()
        return container
    }
    func updateUIView(_ container: UIView, context: Context) {
        context.coordinator.onEditingChanged = onEditingChanged
        context.coordinator.connectTracking()
        let foreground: UIColor = colorScheme == .dark ? .white : .black
        for state in [UIControl.State.normal, .highlighted, .disabled] {
            context.coordinator.volume?.setMinimumVolumeSliderImage(track(foreground.withAlphaComponent(0.6)), for: state)
            context.coordinator.volume?.setMaximumVolumeSliderImage(track(foreground.withAlphaComponent(0.18)), for: state)
        }
    }
    private func track(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 12, height: 6)).image { _ in
            color.setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 12, height: 6), cornerRadius: 3).fill()
        }.resizableImage(withCapInsets: UIEdgeInsets(top: 0, left: 3, bottom: 0, right: 3))
    }
    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        // Removing the controls for immersive lyrics is not a user gesture.
        // Reporting an adjustment here would immediately reveal them again.
        coordinator.slider?.removeTarget(coordinator, action: nil, for: .allEvents)
    }
    final class Coordinator: NSObject {
        weak var volume: MPVolumeView?
        weak var slider: UISlider?
        private var tracking = false
        var onEditingChanged: (Bool) -> Void
        init(_ onEditingChanged: @escaping (Bool) -> Void) { self.onEditingChanged = onEditingChanged }
        func connectTracking() {
            guard let control = volume?.subviews.compactMap({ $0 as? UISlider }).first, control !== slider else { return }
            slider = control
            control.accessibilityLabel = "Volume"
            control.addTarget(self, action: #selector(began), for: .touchDown)
            control.addTarget(self, action: #selector(ended), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
        @objc func began() { tracking = true; onEditingChanged(true) }
        @objc func ended() {
            guard tracking else { return }
            tracking = false; onEditingChanged(false)
        }
    }
}
#endif

private struct PlayerArtworkScale: ViewModifier {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.scaleEffect(store.isPlaying ? 1 : 0.73)
            .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.86), value: store.isPlaying)
    }
}

struct Scrubber: View {
    @EnvironmentObject private var store: MusicStore
    var stacked = false
    var onEditingChanged: (Bool) -> Void = { _ in }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                if !stacked { time(store.position) }
                PlayerBarSlider(value: Binding(get: { min(store.position, store.duration) }, set: { store.seek($0) }),
                    range: 0...max(1, store.duration), label: "Playback position", onEditingChanged: onEditingChanged)
                if !stacked { time(store.duration) }
            }
            if stacked { HStack { time(store.position); Spacer(); Text("−\(Track.time(max(0, store.duration - store.position)))").font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.quiet) } }
        }
    }
    private func time(_ value: Double) -> some View { Text(Track.time(value)).font(.system(size: stacked ? 12 : 10)).monospacedDigit().foregroundStyle(Color.quiet).frame(minWidth: 28) }
}

struct DesktopPlayer: View {
    @EnvironmentObject private var store: MusicStore
    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width >= 620 { content }
            else { CompactPlayer(showsBackground: false) }
        }.frame(height: 46)
        .padding(.horizontal, 22).padding(.vertical, 10)
        .background {
            if #available(iOS 26.0, macOS 26.0, *) {
                Capsule().fill(.clear).glassEffect(.regular, in: Capsule())
            } else { Capsule().fill(.regularMaterial) }
        }
        .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
        .accessibilityElement(children: .contain).accessibilityIdentifier("desktop-mini-player")
    }
    private var content: some View {
        HStack(spacing: 18) {
            Transport()
            Button { store.playerMode = .artwork; store.showsPlayer = true } label: {
                HStack(spacing: 10) {
                    TrackArtwork(track: store.current).frame(width: 46, height: 46).clipShape(RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.current.title).font(.system(size: 13, weight: .semibold))
                        Text(store.current.artist).font(.system(size: 12)).foregroundStyle(.secondary)
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Open now playing: \(store.current.title)")
            Menu { MusicTrackActions(track: store.current) } label: {
                Image(systemName: "ellipsis").font(.system(size: 20, weight: .semibold)).frame(width: 32, height: 36)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Song actions")
            SymbolButton(symbol: "quote.bubble", label: "Show lyrics", size: 22) { store.playerMode = .lyrics; store.showsPlayer = true }
            SymbolButton(symbol: "list.bullet", label: "Open queue", size: 22) { store.playerMode = .queue; store.showsPlayer = true }
        }
    }
}

#if os(macOS)
/// The expanded Mac player uses the whole window. Its controls follow Music's
/// iPad arrangement, with a second column for lyrics/queue on wide windows.
private struct DesktopNowPlaying: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var showsSleepTimer = false
    @ViewState private var showsLyricsTiming = false
    @ViewState private var showsPlaybackDetails = false
    let close: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let expanded = store.playerMode != .artwork
            let columns = expanded && geometry.size.width >= 820
            let compact = geometry.size.height < 690 || geometry.size.width < 520
            VStack(spacing: compact ? 8 : 14) {
                Button(action: close) {
                    Capsule().fill(.secondary.opacity(0.55)).frame(width: 52, height: 4)
                        .frame(width: 100, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Close player")
                    .keyboardShortcut(.escape, modifiers: [])
                    .gesture(DragGesture(minimumDistance: 15).onEnded { if $0.translation.height > 45 { close() } })
                if columns {
                    HStack(alignment: .top, spacing: 48) {
                        musicColumn(compact: compact).frame(maxWidth: 520)
                        secondaryPanel.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }.frame(maxWidth: 1220)
                } else if expanded {
                    compactIdentity
                    secondaryPanel
                    playbackControls(compact: true).frame(maxWidth: 500)
                } else {
                    musicColumn(compact: compact).frame(maxWidth: 500)
                }
                footer
            }.padding(.horizontal, geometry.size.width < 700 ? 28 : 48)
                .padding(.top, 10).padding(.bottom, compact ? 18 : 28)
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .background {
            ZStack {
                Color.paper
                TrackArtwork(track: store.current).blur(radius: 90).scaleEffect(1.5)
                    .opacity(colorScheme == .dark ? 0.85 : 0.5)
                Color.paper.opacity(colorScheme == .dark ? 0.28 : 0.4)
            }.ignoresSafeArea()
        }
        .foregroundStyle(.primary)
        .accessibilityElement(children: .contain).accessibilityIdentifier("now-playing")
        .sheet(isPresented: $showsSleepTimer) { PlayerSleepTimerSheet() }
        .sheet(isPresented: $showsLyricsTiming) { LyricsTimingSheet() }
        .sheet(isPresented: $showsPlaybackDetails) { PlaybackDetailsSheet() }
    }

    private func musicColumn(compact: Bool) -> some View {
        PlayerMusicColumnLayout(spacing: compact ? 14 : 20) {
            TrackArtwork(track: store.current, highResolution: true)
                .clipShape(RoundedRectangle(cornerRadius: 11))
                .shadow(color: .black.opacity(0.2), radius: 22, y: 14)
                .modifier(PlayerArtworkScale())
            identity
            playbackControls(compact: compact)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var identity: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(store.current.title).font(.system(size: 20, weight: .semibold)).lineLimit(1)
                    .help(store.current.title)
                Text(store.current.artist).font(.system(size: 18)).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            favorite
            songMenu
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var compactIdentity: some View {
        HStack(spacing: 12) {
            TrackArtwork(track: store.current).frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 6))
            identity
        }
    }

    private func playbackControls(compact: Bool) -> some View {
        VStack(spacing: compact ? 7 : 12) {
            Scrubber(stacked: true)
                .overlay(alignment: .bottom) {
                    Text(store.streamDescription).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        .padding(.horizontal, 40)
                }
            Transport(large: true, compact: true)
            PlayerVolumeControl().padding(.top, compact ? 2 : 8)
        }.fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var secondaryPanel: some View {
        if store.playerMode == .lyrics {
            MusicLyricsView(largeType: true, onTiming: { showsLyricsTiming = true })
        }
        else { QueueScrollView(verticalPadding: 12) }
    }

    private var favorite: some View {
        Button { store.toggleFavorite(store.current) } label: {
            Image(systemName: store.favorite(store.current) ? "star.fill" : "star")
                .font(.system(size: 22, weight: .medium)).frame(width: 36, height: 40)
        }.buttonStyle(.plain).accessibilityLabel(store.favorite(store.current) ? "Remove from favorites" : "Add to favorites")
    }

    private var songMenu: some View {
        Menu {
            MusicTrackActions(track: store.current)
            Button { showsSleepTimer = true } label: { Label("Sleep timer", systemImage: "moon") }
            Button("Playback Details", systemImage: "waveform.path") { showsPlaybackDetails = true }
            if store.playerMode != .queue {
                Button { showsLyricsTiming = true } label: { Label("Lyrics timing", systemImage: "slider.horizontal.3") }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 20, weight: .semibold)).frame(width: 36, height: 40)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Song actions")
    }

    private var footer: some View {
        HStack(spacing: 18) {
            AudioRoutePicker().frame(width: 36, height: 36).accessibilityLabel("AirPlay")
            Spacer()
            modeButton(.lyrics, symbol: "quote.bubble", label: "Lyrics")
            modeButton(.queue, symbol: "list.bullet", label: "Show queue")
        }.frame(height: 44)
    }

    private func modeButton(_ mode: PlayerMode, symbol: String, label: String) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { store.playerMode = store.playerMode == mode ? .artwork : mode }
        } label: {
            Image(systemName: symbol).font(.system(size: 22)).frame(width: 44, height: 44)
                .background(store.playerMode == mode ? Color.primary.opacity(0.14) : .clear, in: Circle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
}

/// Measure the controls first, then give the square cover the remaining space.
/// All three align to the same width, even when a short window limits the art.
private struct PlayerMusicColumnLayout: Layout {
    let spacing: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 500, height: 650))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let width = min(500, bounds.width)
        let titleHeight = subviews[1].sizeThatFits(.init(width: width, height: nil)).height
        let controlsHeight = subviews[2].sizeThatFits(.init(width: width, height: nil)).height
        let side = max(0, min(width, bounds.height - titleHeight - controlsHeight - spacing * 2))
        let x = bounds.midX - side / 2
        subviews[0].place(at: CGPoint(x: x, y: bounds.minY), proposal: .init(width: side, height: side))
        subviews[1].place(at: CGPoint(x: x, y: bounds.minY + side + spacing), proposal: .init(width: side, height: titleHeight))
        subviews[2].place(at: CGPoint(x: x, y: bounds.minY + side + spacing * 2 + titleHeight), proposal: .init(width: side, height: controlsHeight))
    }
}
#endif

struct CompactPlayer: View {
    @EnvironmentObject private var store: MusicStore
    var showsBackground = true
    var inline = false
    var body: some View {
        content.background {
            if showsBackground {
                if #available(iOS 26.0, macOS 26.0, *) {
                    Capsule().fill(.clear).glassEffect(.regular, in: Capsule())
                } else { Capsule().fill(.regularMaterial) }
            }
        }
    }
    private var content: some View {
        HStack(spacing: 8) {
            Button { store.showsPlayer = true } label: {
                HStack(spacing: 10) {
                    TrackArtwork(track: store.current).frame(width: inline ? 28 : 40, height: inline ? 28 : 40).clipShape(RoundedRectangle(cornerRadius: 7))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.current.title).font(.system(size: 13, weight: .semibold))
                        if !inline { Text(store.current.artist).font(.system(size: 10)).foregroundStyle(Color.quiet) }
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Open now playing")
            SymbolButton(symbol: store.isPlaying || store.isBuffering ? "pause.fill" : "play.fill", label: store.isPlaying ? "Pause" : "Play", size: 21) { store.togglePlayback() }
            if !inline { SymbolButton(symbol: "forward.fill", label: "Next song", size: 20) { store.next() } }
        }.padding(.horizontal, 10).padding(.vertical, inline ? 2 : 8)
    }
}

struct PlayerPage: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @ViewState private var queueVisible = false
    @ViewState private var lyricsVisible = false
    @ViewState private var lyricsAvailable = false
    @ViewState private var controlsHidden = false
    @ViewState private var interaction = 0
    @ViewState private var adjusting = false
    @ViewState private var showsSleepTimer = false
    @ViewState private var showsLyricsTiming = false
    @ViewState private var showsPlaybackDetails = false
    private var expanded: Bool { lyricsVisible || queueVisible }
    private var visibilityTask: String { "\(lyricsVisible):\(lyricsAvailable):\(queueVisible):\(store.isPlaying):\(voiceOver):\(adjusting):\(interaction)" }

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height && geometry.size.height < 600
            let compact = geometry.size.height < 650
            VStack(spacing: 8) {
                dragHandle
                if landscape {
                    HStack(spacing: 32) {
                        presentation(compact: true)
                        if !controlsHidden {
                            controls(compact: true).frame(maxWidth: 420, maxHeight: .infinity, alignment: .bottom)
                                .transition(.opacity)
                        }
                    }.frame(maxHeight: .infinity)
                } else {
                    presentation(compact: compact)
                    if !controlsHidden {
                        controls(compact: compact).frame(maxWidth: 420)
                            .padding(.horizontal, compact ? 0 : 8)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
            .padding(.horizontal, compact ? 22 : 24)
            .padding(.bottom, compact ? 6 : 8)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }.background {
            ZStack {
                Color.paper
                TrackArtwork(track: store.current).blur(radius: 65).scaleEffect(1.4)
                    .opacity(colorScheme == .dark ? 0.65 : 0.32)
                Color.paper.opacity(colorScheme == .dark ? 0.35 : 0.48)
            }.ignoresSafeArea()
        }.foregroundStyle(Color.ink)
            .accessibilityElement(children: .contain).accessibilityIdentifier("now-playing")
            .accessibilityAction(named: "Show playback controls", revealControls)
            .sheet(isPresented: $showsSleepTimer) { PlayerSleepTimerSheet() }
            .sheet(isPresented: $showsLyricsTiming, onDismiss: revealControls) { LyricsTimingSheet() }
            .sheet(isPresented: $showsPlaybackDetails, onDismiss: revealControls) { PlaybackDetailsSheet() }
            .task(id: visibilityTask) {
                guard lyricsVisible, lyricsAvailable, !queueVisible, store.isPlaying, !voiceOver, !adjusting else {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { controlsHidden = false }
                    return
                }
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.45)) { controlsHidden = true }
            }
            .onChange(of: store.current.id) { _, _ in revealControls() }
            #if os(iOS)
            .statusBarHidden(false)
            #endif
            #if os(macOS)
            .frame(width: 500, height: 740)
            #endif
    }

    private var dragHandle: some View {
        Button { dismiss() } label: {
            Capsule().fill(.primary.opacity(0.4)).frame(width: 60, height: 4)
                .frame(width: 100, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Close player")
            .modifier(LegacyPlayerDismissal { dismiss() })
    }

    private func presentation(compact: Bool) -> some View {
        VStack(spacing: compact ? 6 : 12) {
            if expanded { compactIdentity(compact: compact).padding(.horizontal, compact ? 0 : 8) }
            // The cover's unscaled frame stays fixed. Only this region flexes;
            // controls never move when pausing, and the artwork never scrolls.
            GeometryReader { space in
                if queueVisible {
                    QueueScrollView(showsCurrent: false, verticalPadding: 8)
                } else if lyricsVisible {
                    MusicLyricsView(compactOptions: true, onTiming: { showsLyricsTiming = true }, onInteraction: revealControls,
                        onAvailabilityChange: { lyricsAvailable = $0 })
                } else {
                    let side = max(0, min(420, space.size.width, space.size.height))
                    TrackArtwork(track: store.current, highResolution: true).frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: 11))
                        .shadow(color: .black.opacity(0.2), radius: 20, y: 12)
                        .modifier(PlayerArtworkScale())
                        .accessibilityElement(children: .ignore).accessibilityLabel("Album artwork")
                        .accessibilityIdentifier("player-artwork")
                        .accessibilityValue(store.isPlaying ? "Playing" : "Paused")
                        .frame(width: space.size.width, height: space.size.height, alignment: .top)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func controls(compact: Bool) -> some View {
        VStack(spacing: 0) {
            if !expanded { identity(compact: compact).padding(.bottom, compact ? 4 : 16) }
            Scrubber(stacked: true, onEditingChanged: adjustmentChanged)
            Transport(large: true, compact: compact, musicStyle: true)
                .padding(.top, compact ? 4 : 12).padding(.bottom, compact ? 4 : 24)
            PlayerVolumeControl(onEditingChanged: adjustmentChanged)
            footer.padding(.top, compact ? 0 : 12)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func identity(compact: Bool) -> some View {
        HStack(spacing: 4) {
            titles(compact: compact).frame(maxWidth: .infinity, alignment: .leading)
            favoriteButton
            songMenu
        }.frame(minHeight: compact ? 44 : 50)
    }

    private func compactIdentity(compact: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                revealControls()
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
                    queueVisible = false; lyricsVisible = false
                }
            } label: {
                TrackArtwork(track: store.current).frame(width: compact ? 44 : 72, height: compact ? 44 : 72)
                    .clipShape(RoundedRectangle(cornerRadius: compact ? 7 : 10))
            }.buttonStyle(.plain).accessibilityLabel("Show album artwork")
            Button(action: revealControls) {
                titles(compact: true).frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Show playback controls")
                .accessibilityValue("\(store.current.title), \(store.current.artist)")
            favoriteButton
            songMenu
        }.padding(.top, compact ? 0 : 4)
    }

    private func titles(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(store.current.title).font(.system(size: compact ? 17 : 20, weight: .semibold)).lineLimit(1)
                if store.current.explicit == true {
                    Image(systemName: "e.square.fill").font(.system(size: 12)).accessibilityLabel("Explicit")
                }
            }
            Text(store.current.artist).font(.system(size: compact ? 15 : 20)).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var favoriteButton: some View {
        Button { revealControls(); store.toggleFavorite(store.current) } label: {
            Image(systemName: store.favorite(store.current) ? "star.fill" : "star")
                .font(.system(size: 23, weight: .medium)).frame(width: 44, height: 44)
        }.buttonStyle(.plain).accessibilityLabel(store.favorite(store.current) ? "Remove from favorites" : "Add to favorites")
    }

    private var songMenu: some View {
        Menu {
            MusicTrackActions(track: store.current)
            Button { showsSleepTimer = true } label: { Label("Sleep timer", systemImage: "moon") }
            Button("Playback Details", systemImage: "waveform.path") { showsPlaybackDetails = true }
            if !queueVisible {
                Button { showsLyricsTiming = true } label: { Label("Lyrics timing", systemImage: "slider.horizontal.3") }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 22, weight: .semibold)).frame(width: 44, height: 44)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Song actions")
    }

    private var footer: some View {
        HStack {
            modeButton(lyrics: true).frame(maxWidth: .infinity)
            AudioRoutePicker().frame(width: 44, height: 44).accessibilityLabel("AirPlay")
                .frame(maxWidth: .infinity)
            modeButton(lyrics: false).frame(maxWidth: .infinity)
        }.frame(height: 44)
    }

    private func modeButton(lyrics: Bool) -> some View {
        let selected = lyrics ? lyricsVisible : queueVisible
        return Button {
            revealControls()
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
                if lyrics { lyricsVisible.toggle(); queueVisible = false }
                else { queueVisible.toggle(); lyricsVisible = false }
            }
        } label: {
            Image(systemName: lyrics ? (selected ? "quote.bubble.fill" : "quote.bubble") : "list.bullet")
                .font(.system(size: 23)).frame(width: 44, height: 44)
                .foregroundStyle(selected ? Color.ink : Color.quiet)
                .background(selected ? Color.primary.opacity(0.14) : .clear, in: Circle())
                .overlay(alignment: .topTrailing) {
                    if !lyrics && store.autoplayEnabled {
                        Image(systemName: "infinity").font(.system(size: 10, weight: .bold))
                            .padding(4).background(.regularMaterial, in: Circle()).offset(x: 4, y: -5)
                    }
                }
        }.buttonStyle(.plain).accessibilityLabel(lyrics ? "Lyrics" : "Show queue")
            .accessibilityValue(selected ? "Selected" : "")
    }

    private func revealControls() {
        interaction += 1
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { controlsHidden = false }
    }

    private func adjustmentChanged(_ value: Bool) {
        guard adjusting != value else { return }
        adjusting = value
        revealControls()
    }
}

private struct PlaybackDetailsSheet: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.dismiss) private var dismiss
    @ViewState private var inspected: (item: ObjectIdentifier, format: PlaybackAudioFormat?)?

    var body: some View {
        let playback = store.playbackDetails
        let item = playback.map { ObjectIdentifier($0.item) }
        NavigationStack {
            Form {
                Section("Now Playing") {
                    LabeledContent("Song", value: store.current.title)
                    if let playback {
                        LabeledContent("Source", value: playback.source)
                        if let rate = playback.streamBitrate {
                            LabeledContent("Reported stream bitrate", value: bitrate(Double(rate)))
                        }
                        if let client = playback.client { LabeledContent("Stream client", value: client) }
                    }
                }
                Section("Audio Track") {
                    if let item, inspected?.item == item {
                        if let format = inspected?.format {
                            if let codec = format.codec { LabeledContent("Codec", value: codec) }
                            if let rate = format.sampleRate {
                                LabeledContent("Sample rate", value: "\((rate / 1_000).formatted(.number.precision(.fractionLength(0...2)))) kHz")
                            }
                            if let channels = format.channels { LabeledContent("Channels", value: "\(channels)") }
                            if let depth = format.bitDepth { LabeledContent("Source bit depth", value: "\(depth) bit") }
                            if let rate = format.estimatedBitrate {
                                LabeledContent("Estimated bitrate", value: bitrate(rate))
                            }
                            if format.codec == nil && format.sampleRate == nil && format.channels == nil && format.estimatedBitrate == nil {
                                Text("Audio format unavailable.").foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Audio format unavailable.").foregroundStyle(.secondary)
                        }
                    } else if item != nil {
                        ProgressView("Reading audio format…")
                    } else {
                        Text("Audio format appears after a track loads.").foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Playback Details")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task(id: item) {
            guard let item, let playback else { inspected = nil; return }
            let format = await PlaybackAudioFormat.inspect(playback.item.asset)
            guard !Task.isCancelled else { return }
            inspected = (item, format)
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 390)
        #endif
    }

    private func bitrate(_ rate: Double) -> String {
        "\((rate / 1_000).formatted(.number.precision(.fractionLength(0)))) kbps"
    }
}

struct QueueContents: View {
    @EnvironmentObject private var store: MusicStore
    @ViewState private var selecting = false
    @ViewState private var selection: Set<UUID> = []
    @ViewState private var historyExpanded = false
    @ViewState private var playlistSelection: PlaylistSelection?
    var showsCurrent = true

    private struct PlaylistSelection: Identifiable {
        let id = UUID()
        let tracks: [Track]
    }

    var body: some View {
        let upcoming = store.queue.upcoming
        let history = store.showQueueHistory ? Array(store.queue.history) : []
        let selectable = history + upcoming
        let selected = selectable.filter { selection.contains($0.id) }
        VStack(alignment: .leading, spacing: 14) {
            if showsCurrent {
            Text("NOW PLAYING").font(.system(size: 10, weight: .bold)).tracking(1.5).foregroundStyle(Color.bitChord)
            HStack(spacing: 12) {
                TrackArtwork(track: store.current).frame(width: 43, height: 43).clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 4) { Text(store.current.title).font(.headline); Text(store.current.artist).font(.caption).foregroundStyle(Color.quiet) }
                Spacer()
                Image(systemName: "waveform").foregroundStyle(Color.bitChord)
            }
            Divider().padding(.vertical, 6)
            }
            HStack {
                Text(selecting ? "\(selected.count) selected" : "Up Next").font(.title3.bold())
                Spacer()
                if selecting {
                    Button("Select All") {
                        selection = Set(selectable.map(\.id))
                        if !history.isEmpty { historyExpanded = true }
                    }.disabled(selectable.isEmpty)
                    Button("Done", action: endSelection)
                } else if !selectable.isEmpty {
                    Button("Select") { selecting = true }
                }
            }
            if selecting {
                selectionActions(selected)
            } else {
                HStack(spacing: 12) {
                    queueOption("shuffle", label: "Shuffle", selected: store.shuffleEnabled) { store.toggleShuffle() }
                    queueOption(store.queue.repeatMode.symbol, label: "Repeat: \(store.queue.repeatMode.rawValue)", selected: store.queue.repeatMode != .off) {
                        store.queue.repeatMode = store.queue.repeatMode.next
                    }
                    queueOption("infinity", label: "Autoplay", selected: store.autoplayEnabled) { store.autoplayEnabled.toggle() }
                    Spacer()
                }
            }
            if !history.isEmpty {
                DisclosureGroup("Previously Played", isExpanded: $historyExpanded) {
                    ForEach(history) { entry in
                        if selecting { selectionRow(entry) }
                        else { queueTrackButton(entry) { store.replayQueueHistory(entry) }.padding(.vertical, 4) }
                    }
                }
            }
            if upcoming.isEmpty { Text("All caught up. Add songs with Play Next or Add to Queue.").font(.subheadline).foregroundStyle(Color.quiet).padding(.vertical, 15) }
            ForEach(Array(upcoming.enumerated()), id: \.element.id) { index, entry in
                let startsSection = index == 0 || upcoming[index - 1].tier != entry.tier
                if startsSection {
                    Text(heading(for: entry.tier)).font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.quiet)
                        .accessibilityAddTraits(.isHeader)
                }
                if selecting { selectionRow(entry) }
                else { upcomingRow(entry, startsSection: startsSection) }
            }
            if !selecting { savePlaylistButton.padding(.top, 10) }
            if store.notice == "Playlist saved to your library" {
                Label("Saved to your library", systemImage: "checkmark.circle").font(.caption).foregroundStyle(Color.quiet)
            }
        }
        .onChange(of: selectable.map(\.id)) { _, liveIDs in
            selection.formIntersection(liveIDs)
            if liveIDs.isEmpty { endSelection() }
        }
        .sheet(item: $playlistSelection) { request in
            MusicPlaylistPicker(music: store.music, tracks: request.tracks, onSaved: endSelection)
                .environmentObject(store)
        }
        .alert("Save queue as a playlist", isPresented: $store.showsPlaylistPrompt) {
            TextField("Playlist name", text: $store.playlistName)
            Button("Cancel", role: .cancel) { store.playlistName = "" }
            Button("Save") { store.savePlaylist() }.disabled(store.playlistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if store.musicSession.connected && store.queue.entries.allSatisfy({ $0.track.isYouTube }) {
                Button("Save to YouTube Music") { store.saveYouTubePlaylist() }.disabled(store.playlistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } message: { Text("Keep these songs together in your library.") }
    }
    private func endSelection() {
        selecting = false
        selection.removeAll()
    }
    private func selectionActions(_ entries: [QueueEntry]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { selectionButtons(entries) }
            VStack(alignment: .leading) { selectionButtons(entries) }
        }.buttonStyle(.bordered)
    }
    @ViewBuilder private func selectionButtons(_ entries: [QueueEntry]) -> some View {
        let tracks = entries.map(\.track)
        Button("Add to Playlist", systemImage: "text.badge.plus") {
            playlistSelection = PlaylistSelection(tracks: tracks)
        }.disabled(tracks.isEmpty)
        Button("Download", systemImage: "arrow.down.circle") {
            store.download(tracks)
            endSelection()
        }.disabled(!tracks.contains(where: \.isYouTube))
        Button("Remove", systemImage: "minus.circle", role: .destructive) {
            store.removeQueueEntries(Set(entries.map(\.id)))
            endSelection()
        }.disabled(tracks.isEmpty)
    }
    private func selectionRow(_ entry: QueueEntry) -> some View {
        let selected = selection.contains(entry.id)
        return Button {
            if selected { selection.remove(entry.id) }
            else { selection.insert(entry.id) }
        } label: {
            HStack(spacing: 11) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.bitChord : Color.quiet)
                queueTrackLabel(entry)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .padding(.vertical, 4)
    }
    private func upcomingRow(_ entry: QueueEntry, startsSection: Bool) -> some View {
        HStack(spacing: 9) {
            queueTrackButton(entry) { store.selectQueue(entry) }
                .contextMenu {
                    Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                        store.queue.moveToPlayNext(entry.id)
                    }
                }
            SymbolButton(symbol: "arrow.up", label: "Move \(entry.track.title) earlier", size: 12, color: .quiet) {
                store.queue.moveUp(entry.id)
            }.disabled(startsSection)
            SymbolButton(symbol: "minus.circle", label: "Remove \(entry.track.title) from queue", size: 16, color: .quiet) {
                store.removeQueueEntries([entry.id])
            }
        }
        .padding(.vertical, 3)
        .draggable(entry.id.uuidString)
        .dropDestination(for: String.self) { values, _ in
            guard let value = values.first, let id = UUID(uuidString: value),
                  let from = store.queue.entries.firstIndex(where: { $0.id == id }),
                  let to = store.queue.entries.firstIndex(where: { $0.id == entry.id }) else { return false }
            return store.queue.moveUpcoming(from: from, to: to)
        }
    }
    private func queueTrackButton(_ entry: QueueEntry, action: @escaping () -> Void) -> some View {
        Button(action: action) { queueTrackLabel(entry) }.buttonStyle(.plain)
    }
    private func queueTrackLabel(_ entry: QueueEntry) -> some View {
        HStack(spacing: 11) {
            TrackArtwork(track: entry.track).frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.track.title).font(.system(size: 13, weight: .medium))
                Text(entry.track.artist).font(.system(size: 10)).foregroundStyle(Color.quiet)
            }.lineLimit(1)
            Spacer()
        }.contentShape(Rectangle())
    }
    private func heading(for tier: QueueTier) -> String {
        switch tier {
        case .manual: "Next in Queue"
        case .context: "From Your Selection"
        case .recommendation: "Recommendations"
        }
    }
    private func queueOption(_ symbol: String, label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19)).frame(width: 44, height: 40)
                .foregroundStyle(selected ? Color.ink : Color.quiet)
                .background(selected ? Color.primary.opacity(0.15) : .clear, in: Capsule())
        }.buttonStyle(.plain).accessibilityLabel(label).accessibilityValue(selected ? "On" : "Off")
    }
    private var savePlaylistAction: some View {
        Button { store.showsPlaylistPrompt = true } label: {
            Label("Save Playlist", systemImage: "music.note.list")
                .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(12)
                .foregroundStyle(.primary)
        }
    }
    @ViewBuilder private var savePlaylistButton: some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            savePlaylistAction.buttonStyle(.glass)
                .buttonBorderShape(.capsule)
        } else {
            savePlaylistAction.buttonStyle(.plain)
                .background(.thinMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5) }
        }
    }
}

private struct QueueScrollView: View {
    @EnvironmentObject private var store: MusicStore
    var showsCurrent = true
    var verticalPadding: CGFloat = 0

    var body: some View {
        ScrollView {
            QueueContents(showsCurrent: showsCurrent).padding(.vertical, verticalPadding)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 4) {
            if let count = store.undoableQueueRemovalCount {
                HStack {
                    Text(count == 1 ? "Song removed from queue" : "\(count) songs removed from queue")
                        .font(.subheadline)
                    Spacer(minLength: 8)
                    Button("Undo", action: store.undoQueueRemoval)
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Undo queue removal")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

struct QueueSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 20) {
            HStack { Text("Your queue").font(.title2.bold()); Spacer(); SymbolButton(symbol: "xmark", label: "Close queue") { dismiss() } }
            QueueScrollView()
        }.padding(26).foregroundStyle(Color.ink).background(Color.paper)
            #if os(macOS)
            .frame(width: 460, height: 620)
            #endif
    }
}

#if os(iOS)
struct AudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView { let view = AVRoutePickerView(); view.tintColor = .secondaryLabel; return view }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
#endif

#if os(macOS)
struct AudioRoutePicker: NSViewRepresentable {
    @EnvironmentObject private var store: MusicStore
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.isRoutePickerButtonBordered = false
        view.setRoutePickerButtonColor(.secondaryLabelColor, for: .normal)
        view.player = store.player
        return view
    }
    func updateNSView(_ view: AVRoutePickerView, context: Context) { view.player = store.player }
}
#endif
