import SwiftUI

struct MusicEqualizerView: View {
    @EnvironmentObject private var store: MusicStore
    var body: some View {
        Form {
            Section {
                Toggle("Equalizer", isOn: $store.equalizer.enabled).accessibilityIdentifier("equalizer-enabled")
                if store.equalizer.enabled, let warning = store.equalizerWarning { Text(warning).font(.caption).foregroundStyle(.secondary) }
                else if store.equalizer.enabled && store.equalizerActive { Label("Applied to this track", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary) }
            }
            Section {
                Picker("Mode", selection: $store.equalizer.mode) {
                    Text("Dynamic").tag(EqualizerMode.tone)
                    Text("Manual").tag(EqualizerMode.manual)
                }.pickerStyle(.segmented)
            }.disabled(!store.equalizer.enabled)
            if store.equalizer.mode == .tone {
                Section {
                    EqualizerTonePad(settings: $store.equalizer)
                    HStack {
                        Text(store.equalizer.toneX == 0 ? "Balanced" : "\(abs(store.equalizer.toneX)) \(abs(store.equalizer.toneX) == 1 ? "step" : "steps") \(store.equalizer.toneX < 0 ? "warmer" : "brighter")")
                        Spacer()
                        Text(store.equalizer.toneY == 0 ? "Neutral mids" : "Mids \(store.equalizer.toneY > 0 ? "forward" : "scooped") \(abs(store.equalizer.toneY))")
                    }.font(.caption).foregroundStyle(.secondary)
                    Picker("Range", selection: $store.equalizer.focused) { Text("Broad").tag(false); Text("Focused").tag(true) }.pickerStyle(.segmented)
                    Button("Reset Tone") { store.equalizer.toneX = 0; store.equalizer.toneY = 0 }
                } header: { Text("Tone") } footer: {
                    Text("Drag left for warmth, right for brightness, up to bring the mids forward, or down to scoop them. \(store.equalizer.focused ? "Focused changes narrower ranges." : "Broad changes wider ranges.")")
                }.disabled(!store.equalizer.enabled)
            } else {
                Section {
                    Picker("Preset", selection: Binding(get: { store.equalizer.preset.name }, set: { name in
                        if let preset = EqualizerPreset.all.first(where: { $0.name == name }) { store.equalizer.bands = preset.bands }
                    })) {
                        if store.equalizer.preset == .custom { Text("Custom").tag("Custom") }
                        ForEach(EqualizerPreset.all) { Text($0.name).tag($0.name) }
                    }.accessibilityIdentifier("equalizer-preset")
                    HStack(spacing: 6) {
                        ForEach(0..<7) { index in
                            EqualizerBand(gain: $store.equalizer.bands[index], frequency: ["60", "150", "400", "1k", "2.5k", "6k", "14k"][index])
                        }
                    }.padding(.vertical, 12)
                    Button("Reset Bands") { store.equalizer.bands = EqualizerPreset.all[0].bands }
                } header: { Text("Bands") } footer: { Text("Adjust each band by up to 12 dB. The first and last sliders shape the bass and treble beyond their labelled frequencies.") }
                    .disabled(!store.equalizer.enabled)
            }
            Section {
                HStack {
                    Text("L").foregroundStyle(.secondary)
                    Slider(value: $store.equalizer.balance, in: -1...1, step: 0.01).tint(.primary).accessibilityLabel("Stereo balance")
                    Text("R").foregroundStyle(.secondary)
                }
                HStack {
                    Text(abs(store.equalizer.balance) < 0.005 ? "Centered" : "\(Int(abs(store.equalizer.balance) * 100))% \(store.equalizer.balance < 0 ? "left" : "right")").font(.caption).foregroundStyle(.secondary)
                    Spacer(); Button("Center") { store.equalizer.balance = 0 }
                }
            } header: { Text("Balance") } footer: { Text("Shifts stereo sound towards one ear by quietening the other. Mono audio stays centered.") }
                .disabled(!store.equalizer.enabled)
        }.formStyle(.grouped).navigationTitle("Equalizer")
    }
}

private struct EqualizerBand: View {
    @Binding var gain: Double
    let frequency: String
    var body: some View {
        VStack(spacing: 10) {
            Text(gain == 0 ? "0" : String(format: "%+.1f", gain)).font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            GeometryReader { geometry in
                let available = max(1, geometry.size.height - 24)
                let y = 12 + (12 - gain) / 24 * available
                ZStack(alignment: .top) {
                    Capsule().fill(.primary.opacity(0.12)).frame(width: 4)
                    Rectangle().fill(.secondary.opacity(0.3)).frame(height: 1).offset(y: geometry.size.height / 2)
                    Circle().fill(.primary).frame(width: 22, height: 22).offset(y: y - 11)
                }.frame(maxWidth: .infinity).contentShape(Rectangle())
                    .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { event in
                        let value = 12 - (event.location.y - 12) / available * 24
                        gain = min(12, max(-12, (value * 2).rounded() / 2))
                    })
            }.frame(height: 170)
            Text(frequency).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore).accessibilityLabel("\(frequency) Hz band").accessibilityValue("\(gain, specifier: "%.1f") decibels")
            .accessibilityAdjustableAction { direction in gain = min(12, max(-12, gain + (direction == .increment ? 0.5 : -0.5))) }
    }
}

private struct EqualizerTonePad: View {
    @Binding var settings: EqualizerSettings
    var body: some View {
        VStack(spacing: 10) {
            Text("Forward").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Text("Warm").font(.caption).foregroundStyle(.secondary)
                GeometryReader { geometry in
                    let width = max(1, geometry.size.width - 28), height = max(1, geometry.size.height - 28)
                    ZStack {
                        RoundedRectangle(cornerRadius: 14).fill(.primary.opacity(0.04))
                        Canvas { context, _ in
                            for x in 0...10 { for y in 0...10 {
                                let point = CGPoint(x: 14 + width * Double(x) / 10, y: 14 + height * Double(y) / 10)
                                context.fill(Path(ellipseIn: CGRect(x: point.x - 1.5, y: point.y - 1.5, width: 3, height: 3)), with: .color(.secondary.opacity(x == 5 || y == 5 ? 0.5 : 0.25)))
                            } }
                        }
                        Circle().fill(.background).overlay(Circle().stroke(.primary, lineWidth: 2)).frame(width: 26, height: 26)
                            .position(x: 14 + width * Double(settings.toneX + 5) / 10, y: 14 + height * Double(5 - settings.toneY) / 10)
                    }.contentShape(Rectangle())
                        .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { event in
                            var value = settings
                            value.toneX = min(5, max(-5, Int(((event.location.x - 14) / width * 10 - 5).rounded())))
                            value.toneY = min(5, max(-5, Int((5 - (event.location.y - 14) / height * 10).rounded())))
                            settings = value
                        })
                }.frame(height: 190)
                Text("Bright").font(.caption).foregroundStyle(.secondary)
            }
            Text("Scooped").font(.caption).foregroundStyle(.secondary)
        }.accessibilityElement(children: .ignore).accessibilityLabel("Tone pad")
            .accessibilityValue("Brightness \(settings.toneX), mid contour \(settings.toneY)")
            .accessibilityAction(named: "Warmer") { settings.toneX = max(-5, settings.toneX - 1) }
            .accessibilityAction(named: "Brighter") { settings.toneX = min(5, settings.toneX + 1) }
            .accessibilityAction(named: "Bring mids forward") { settings.toneY = min(5, settings.toneY + 1) }
            .accessibilityAction(named: "Scoop mids") { settings.toneY = max(-5, settings.toneY - 1) }
    }
}
