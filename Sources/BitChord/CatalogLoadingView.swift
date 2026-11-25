import SwiftUI

struct CatalogLoadingView: View {
    enum Style { case feed, detail, rows }
    var style: Style = .feed
    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            if style == .detail {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: 25) {
                        ShimmerBlock(radius: 14).frame(width: 220, height: 220)
                        heading.frame(minWidth: 200, maxWidth: 440)
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        ShimmerBlock(radius: 14).frame(width: 260, height: 260).frame(maxWidth: .infinity)
                        heading
                    }
                }
                rows
            } else if style == .rows {
                rows
            } else {
                ForEach(0..<2, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 15) {
                        ShimmerBlock().frame(width: 150, height: 24)
                        ScrollView(.horizontal) {
                            HStack(alignment: .top, spacing: 16) {
                                ForEach(0..<6, id: \.self) { index in
                                    VStack(alignment: .leading, spacing: 10) {
                                        ShimmerBlock(radius: 12).frame(width: 170, height: 170)
                                        ShimmerBlock().frame(width: index.isMultiple(of: 2) ? 144 : 118, height: 14)
                                        ShimmerBlock().frame(width: 96, height: 11)
                                    }
                                }
                            }
                        }.scrollIndicators(.hidden).disabled(true)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore).accessibilityLabel("Loading music")
            .allowsHitTesting(false)
    }
    private var heading: some View {
        VStack(alignment: .leading, spacing: 14) {
            ShimmerBlock().frame(width: 76, height: 10)
            ShimmerBlock().frame(height: 32)
            ShimmerBlock().frame(width: 170, height: 14)
            HStack(spacing: 12) {
                ShimmerBlock(radius: 18).frame(width: 82, height: 36)
                ShimmerBlock(radius: 18).frame(width: 100, height: 36)
            }.padding(.top, 6)
        }
    }
    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { index in
                HStack(spacing: 12) {
                    ShimmerBlock(radius: 6).frame(width: 46, height: 46)
                    VStack(alignment: .leading, spacing: 8) {
                        ShimmerBlock().frame(maxWidth: index.isMultiple(of: 2) ? 240 : 180).frame(height: 13)
                        ShimmerBlock().frame(maxWidth: 110).frame(height: 10)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    ShimmerBlock().frame(width: 28, height: 10)
                }.padding(.vertical, 9)
            }
        }
    }
}

struct ShimmerBlock: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var sweeping = false
    var radius: CGFloat = 5

    var body: some View {
        RoundedRectangle(cornerRadius: radius).fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.065))
            .overlay {
                if !reduceMotion {
                    GeometryReader { geometry in
                        let width = geometry.size.width
                        LinearGradient(colors: [.clear, .white.opacity(colorScheme == .dark ? 0.11 : 0.65), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: width * 0.8)
                            .offset(x: sweeping ? width * 1.2 : -width)
                            .animation(.linear(duration: 1.4).repeatForever(autoreverses: false), value: sweeping)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .onAppear { sweeping = true }
            .accessibilityHidden(true)
    }
}
