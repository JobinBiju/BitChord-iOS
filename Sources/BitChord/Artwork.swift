import SwiftUI

// Explicit property-wrapper alias avoids requiring the new SDK State macro.
typealias ViewState<Value> = State<Value>

extension Color {
    static let bitChord = Color.primary
    static let ink = Color.primary
    static let quiet = Color.secondary
    #if os(macOS)
    static let paper = Color(nsColor: .textBackgroundColor)
    static let surface = Color(nsColor: .controlBackgroundColor)
    #else
    static let paper = Color(uiColor: .systemBackground)
    static let surface = Color(uiColor: .secondarySystemBackground)
    #endif
    static let line = Color.primary.opacity(0.08)
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

/// Original vector artwork. No images from the reference app are bundled.
struct Artwork: View {
    var index: Int
    var titled = false
    static let palettes: [[UInt32]] = [
        [0xF2BCA2, 0xC94B43, 0x7A243E], [0xA7D8CC, 0x407D7B, 0x173B4E],
        [0x9C92D7, 0x4A337B, 0x1A1C42], [0xE8C1E0, 0x9E77AB, 0x433B6B],
        [0xD9DF96, 0x8D9B55, 0x3C5746], [0x70A9B9, 0x396482, 0x152C4F],
        [0xEFCD85, 0xD88E53, 0x9A4B42], [0xB5C8E3, 0x6887B1, 0x30476D]
    ]
    var colors: [Color] { Self.palettes[abs(index) % 8].map(Color.init(hex:)) }
    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            ZStack {
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                if index % 3 == 0 {
                    Circle().fill(Color(hex: 0xFFE9C2)).frame(width: w * 0.43, height: w * 0.43)
                        .position(x: w * 0.55, y: h * 0.35)
                    Canvas { context, size in
                        for row in 0..<9 {
                            let offset = CGFloat(row) * size.height * 0.066
                            var path = Path()
                            path.move(to: CGPoint(x: -size.width * 0.2, y: size.height * 0.68 + offset))
                            path.addCurve(to: CGPoint(x: size.width * 1.2, y: size.height * 0.52 + offset), control1: CGPoint(x: size.width * 0.3, y: size.height * 0.28 + offset), control2: CGPoint(x: size.width * 0.7, y: size.height * 0.9 + offset))
                            context.stroke(path, with: .color(colors[2].opacity(0.32)), lineWidth: size.height * 0.027)
                        }
                    }
                } else if index % 3 == 1 {
                    ForEach(0..<5) { n in
                        Ellipse().stroke(Color.white.opacity(0.22), lineWidth: w * 0.08)
                            .frame(width: w * (0.48 + Double(n) * 0.26), height: h * (0.7 + Double(n) * 0.27))
                            .rotationEffect(.degrees(-33)).offset(x: w * 0.22, y: h * 0.15)
                    }
                    Circle().fill(colors[0].opacity(0.5)).frame(width: w * 0.33).blur(radius: w * 0.05)
                        .offset(x: -w * 0.2, y: -h * 0.15)
                } else {
                    ForEach(0..<7) { n in
                        RoundedRectangle(cornerRadius: w * 0.02)
                            .fill(LinearGradient(colors: [.white.opacity(0.2), .clear], startPoint: .top, endPoint: .bottom))
                            .frame(width: w * 0.27, height: h * 1.5)
                            .rotationEffect(.degrees(35)).offset(x: CGFloat(n - 3) * w * 0.2, y: h * 0.15)
                    }
                    Circle().fill(Color(hex: 0xF7BCC9)).frame(width: w * 0.2, height: w * 0.2)
                        .position(x: w * 0.72, y: h * 0.24)
                }
            }.frame(width: w, height: h).clipped().overlay {
                if titled {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("BITCHORD SESSIONS").font(.system(size: max(8, w * 0.035), weight: .semibold)).tracking(w * 0.012)
                        Spacer()
                        Text(["A softer\nstart.", "Room to\nbreathe.", "Midnight\ncolors.", "Slow\nmotion.", "In full\nbloom.", "Night\ndrive.", "Hello,\ndaybreak.", "The blue\nhour."][abs(index) % 8])
                            .font(.system(size: w * 0.14, weight: .bold, design: .serif)).tracking(-w * 0.004)
                            .lineSpacing(-w * 0.025)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .foregroundStyle(.white).padding(w * 0.085)
                    .shadow(color: .black.opacity(0.1), radius: 5, y: 1)
                }
            }
        }.accessibilityHidden(true)
    }
}

struct SymbolButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 18
    var color: Color = .ink
    var action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: size, weight: .medium)).foregroundStyle(color).frame(minWidth: 40, minHeight: 40).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(label).help(label)
    }
}

struct EmptyMessage: View {
    let symbol: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 36, weight: .light)).foregroundStyle(Color.bitChord)
            Text(title).font(.title3.bold()).foregroundStyle(Color.ink)
            Text(detail).font(.subheadline).foregroundStyle(Color.quiet).multilineTextAlignment(.center).frame(maxWidth: 340)
        }.frame(maxWidth: .infinity).padding(.vertical, 48).padding(.horizontal, 20)
    }
}
