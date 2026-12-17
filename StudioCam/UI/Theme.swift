import AppKit
import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: alpha
        )
    }
}

enum StudioPalette {
    static let canvas = Color(hex: 0x10100E)
    static let surface = Color(hex: 0x181714)
    static let raised = Color(hex: 0x22201C)
    static let raisedHover = Color(hex: 0x2C2923)
    static let inset = Color(hex: 0x0D0D0B)
    static let hairline = Color(hex: 0x35312A)
    static let ink = Color(hex: 0xF4F0E7)
    static let inkMuted = Color(hex: 0xA6A093)
    static let inkFaint = Color(hex: 0x746E63)
    static let coral = Color(hex: 0xFF5D3B)
    static let coralDeep = Color(hex: 0xC9351D)
    static let amber = Color(hex: 0xEFB24A)
    static let mint = Color(hex: 0x7DD3A7)
    static let danger = Color(hex: 0xFF7A63)
    static let glass = Color.black.opacity(0.62)
}

extension Font {
    static func studioSerif(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }

    static func studioUI(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    static func studioMono(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// Warm graphite backdrop with a soft studio-light glow in the top-right corner.
struct StudioBackground: View {
    var body: some View {
        ZStack {
            StudioPalette.canvas
            RadialGradient(
                colors: [Color(hex: 0x3B2315).opacity(0.55), Color.clear],
                center: UnitPoint(x: 0.82, y: -0.12),
                startRadius: 10,
                endRadius: 680
            )
            RadialGradient(
                colors: [Color(hex: 0x25231E).opacity(0.65), Color.clear],
                center: UnitPoint(x: 0.05, y: 1.08),
                startRadius: 10,
                endRadius: 560
            )
        }
        .ignoresSafeArea()
    }
}

/// App mark: a coral lens ring with a small amber audio waveform.
struct BrandMark: View {
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.31, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(hex: 0x302B25), Color(hex: 0x171614)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.31, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 0.8)
                )

            Circle()
                .stroke(
                    LinearGradient(
                        colors: [Color(hex: 0xFF7A57), StudioPalette.coral],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: size * 0.105
                )
                .frame(width: size * 0.62, height: size * 0.62)

            HStack(alignment: .center, spacing: size * 0.07) {
                Capsule().fill(StudioPalette.amber).frame(width: size * 0.075, height: size * 0.19)
                Capsule().fill(StudioPalette.ink).frame(width: size * 0.075, height: size * 0.34)
                Capsule().fill(StudioPalette.amber).frame(width: size * 0.075, height: size * 0.19)
            }
        }
        .frame(width: size, height: size)
    }
}
