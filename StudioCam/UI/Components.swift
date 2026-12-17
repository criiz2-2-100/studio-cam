import AppKit
import SwiftUI

// MARK: - Button styles

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

enum StudioButtonKind {
    case primary
    case secondary
    case ghost
}

struct StudioActionButton: View {
    let title: String
    var systemImage: String?
    var kind: StudioButtonKind = .secondary
    var compact: Bool = false
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    init(
        _ title: String,
        systemImage: String? = nil,
        kind: StudioButtonKind = .secondary,
        compact: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.kind = kind
        self.compact = compact
        self.action = action
    }

    private var foreground: Color {
        switch kind {
        case .primary: return StudioPalette.canvas
        case .secondary: return StudioPalette.ink
        case .ghost: return hovering ? StudioPalette.ink : StudioPalette.inkMuted
        }
    }

    private var background: Color {
        switch kind {
        case .primary: return hovering ? Color(hex: 0xFFFBF2) : StudioPalette.ink
        case .secondary: return hovering ? StudioPalette.raisedHover : StudioPalette.raised
        case .ghost: return hovering ? StudioPalette.raised.opacity(0.9) : Color.clear
        }
    }

    private var border: Color {
        switch kind {
        case .primary: return Color.clear
        case .secondary: return hovering ? StudioPalette.ink.opacity(0.22) : StudioPalette.hairline
        case .ghost: return Color.clear
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold))
                }
                Text(title)
                    .font(.studioUI(compact ? 11.5 : 12.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 10 : 13)
            .padding(.vertical, compact ? 6 : 7.5)
            .background(
                RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
                    .fill(background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
                    .stroke(border, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .onHover { hovering = $0 }
        .opacity(isEnabled ? 1 : 0.42)
        .animation(.easeOut(duration: 0.14), value: hovering)
    }
}

// MARK: - Small indicators

struct StatusDot: View {
    let color: Color
    var pulsing: Bool = false
    var size: CGFloat = 8

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bright = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .opacity(pulsing && !reduceMotion ? (bright ? 0.35 : 1.0) : 1.0)
            .onAppear {
                guard pulsing, !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                    bright = true
                }
            }
    }
}

struct MiniLevelBars: View {
    let level: Float
    let color: Color
    var idleOpacity: Double = 0.4

    private let factors: [CGFloat] = [0.55, 1.0, 0.72, 0.9]

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(factors.enumerated()), id: \.offset) { _, factor in
                let strength = CGFloat(min(1.0, max(0.0, level) * 3.0))
                Capsule()
                    .fill(color.opacity(level > 0.005 ? 0.95 : idleOpacity))
                    .frame(width: 2.5, height: 3.5 + factor * (2.5 + strength * 11.5))
            }
        }
        .frame(width: 16, height: 18, alignment: .center)
        .animation(.easeOut(duration: 0.09), value: level)
    }
}

/// A 28-bar level display used in the Logic Pro sound popover.
struct AudioLevelMeter: View {
    let level: Float
    let connected: Bool

    private let barCount = 28

    private func heightFactor(_ index: Int) -> CGFloat {
        let position = Double(index) / Double(max(1, barCount - 1))
        let wave = 0.55 + 0.45 * sin(position * Double.pi)
        let ripple = 0.82 + 0.18 * sin(Double(index) * 1.7 + 0.6)
        return CGFloat(wave * ripple)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Input level")
                    .font(.studioUI(11.5, weight: .medium))
                    .foregroundStyle(StudioPalette.inkMuted)
                Spacer()
                Text(dbLabel)
                    .font(.studioMono(11, weight: .medium))
                    .foregroundStyle(connected && level > 0.001 ? StudioPalette.amber : StudioPalette.inkFaint)
            }

            HStack(alignment: .bottom, spacing: 3) {
                ForEach(0..<barCount, id: \.self) { index in
                    let normalized = connected ? CGFloat(min(1.0, max(0.0, level) * 2.5)) : 0
                    let energy = normalized * heightFactor(index)
                    let height = 4 + energy * 30
                    Capsule()
                        .fill(barColor(energy: energy, active: connected))
                        .frame(maxWidth: .infinity)
                        .frame(height: height)
                }
            }
            .frame(height: 36, alignment: .bottom)
            .animation(.easeOut(duration: 0.1), value: level)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(StudioPalette.inset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(StudioPalette.hairline.opacity(0.8), lineWidth: 1)
        )
    }

    private var dbLabel: String {
        guard connected, level > 0.001 else { return "No signal" }
        let db = 20 * log10(max(Double(level), 0.00001))
        return String(format: "%.0f dB", max(-60, db))
    }

    private func barColor(energy: CGFloat, active: Bool) -> Color {
        guard active else { return StudioPalette.hairline.opacity(0.75) }
        if energy > 0.78 { return StudioPalette.coral }
        return StudioPalette.amber.opacity(energy > 0.03 ? 0.95 : 0.28)
    }
}

// MARK: - Record button

private struct RecordingPulseRing: View {
    @State private var animate = false

    var body: some View {
        Circle()
            .stroke(StudioPalette.coral.opacity(0.65), lineWidth: 1.5)
            .frame(width: 78, height: 78)
            .scaleEffect(animate ? 1.22 : 0.96)
            .opacity(animate ? 0.0 : 0.7)
            .onAppear {
                withAnimation(.easeOut(duration: 1.35).repeatForever(autoreverses: false)) {
                    animate = true
                }
            }
            .allowsHitTesting(false)
    }
}

struct RecordButton: View {
    let phase: RecordingPhase
    let canStart: Bool
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var enabled: Bool {
        phase == .recording || (phase == .idle && canStart)
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                if phase == .recording, !reduceMotion {
                    RecordingPulseRing()
                }

                Circle()
                    .fill(StudioPalette.surface)
                    .frame(width: 76, height: 76)
                    .overlay(
                        Circle().stroke(
                            phase == .recording || (hovering && enabled)
                                ? StudioPalette.coral.opacity(0.9)
                                : StudioPalette.hairline,
                            lineWidth: 1.5
                        )
                    )
                    .shadow(color: Color.black.opacity(0.35), radius: 8, x: 0, y: 4)

                if phase == .recording {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(StudioPalette.ink)
                        .frame(width: 22, height: 22)
                        .scaleEffect(hovering ? 1.08 : 1.0)
                } else if phase == .starting || phase == .stopping {
                    ProgressView()
                        .controlSize(.small)
                        .tint(StudioPalette.ink)
                } else {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color(hex: 0xFF7352), StudioPalette.coral, StudioPalette.coralDeep],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 52, height: 52)
                        .overlay(
                            Circle()
                                .stroke(Color.white.opacity(0.22), lineWidth: 0.8)
                        )
                        .shadow(
                            color: StudioPalette.coral.opacity(enabled ? 0.38 : 0),
                            radius: hovering ? 17 : 11,
                            x: 0,
                            y: 3
                        )
                        .scaleEffect(hovering && enabled ? 1.045 : 1.0)
                        .opacity(enabled ? 1 : 0.32)
                }
            }
            .frame(width: 104, height: 96)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.26, dampingFraction: 0.8), value: hovering)
        .accessibilityLabel(phase == .recording ? "Stop and save recording" : "Start recording")
        .help(phase == .recording ? "Stop and save (⌘R)" : "Start recording (⌘R)")
    }
}

// MARK: - Recording overlays

struct RecordingBadge: View {
    let elapsed: TimeInterval
    let stopping: Bool

    var body: some View {
        HStack(spacing: 9) {
            StatusDot(color: StudioPalette.coral, pulsing: !stopping, size: 8)
            Text(stopping ? "Saving" : "Recording")
                .font(.studioUI(12.5, weight: .semibold))
                .foregroundStyle(StudioPalette.ink)
            Rectangle()
                .fill(Color.white.opacity(0.2))
                .frame(width: 1, height: 13)
            Text(Timecode.string(elapsed))
                .font(.studioMono(13.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(StudioPalette.ink)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(
            Capsule(style: .continuous)
                .fill(Color.black.opacity(0.64))
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.3), radius: 8, x: 0, y: 3)
    }
}

struct SilentWarningBadge: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.slash.fill")
                .font(.system(size: 10.5, weight: .semibold))
            Text("No Logic audio")
                .font(.studioUI(11.5, weight: .semibold))
        }
        .foregroundStyle(StudioPalette.amber)
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(Capsule(style: .continuous).fill(Color.black.opacity(0.64)))
        .overlay(Capsule(style: .continuous).stroke(StudioPalette.amber.opacity(0.35), lineWidth: 1))
    }
}

// MARK: - Popover rows

struct PopoverRowButton: View {
    let title: String
    let subtitle: String?
    let systemImage: String
    let selected: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selected ? StudioPalette.amber : StudioPalette.inkMuted)
                    .frame(width: 22, height: 22)
                    .background(
                        Circle().fill(selected ? StudioPalette.amber.opacity(0.13) : StudioPalette.raised)
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.studioUI(12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(StudioPalette.ink)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.studioUI(11, weight: .regular))
                            .foregroundStyle(StudioPalette.inkFaint)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(StudioPalette.amber)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? StudioPalette.raised : (hovering ? StudioPalette.raised.opacity(0.55) : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(selected ? StudioPalette.hairline : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Key hint & notice

struct KeyHint: View {
    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                keyCap("⌘")
                keyCap("R")
            }
            Text("to record")
                .font(.studioUI(11.5, weight: .medium))
                .foregroundStyle(StudioPalette.inkFaint)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Press Command R to record")
    }

    private func keyCap(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(StudioPalette.inkMuted)
            .frame(minWidth: 21, minHeight: 21)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(StudioPalette.raised)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(StudioPalette.hairline, lineWidth: 1)
            )
    }
}

struct NoticeBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(StudioPalette.danger)
            Text(message)
                .font(.studioUI(12.5, weight: .medium))
                .foregroundStyle(StudioPalette.ink)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(StudioPalette.inkMuted)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(StudioPalette.raisedHover))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss message")
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(StudioPalette.raised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(StudioPalette.danger.opacity(0.28), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.4), radius: 16, x: 0, y: 8)
        .frame(maxWidth: 560)
    }
}

// MARK: - Window chrome

struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowAccessView {
        WindowAccessView()
    }

    func updateNSView(_ nsView: WindowAccessView, context: Context) {
        nsView.configureWindow()
    }
}

final class WindowAccessView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureWindow()
    }

    func configureWindow() {
        guard let window else { return }
        window.isMovableByWindowBackground = true
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = true
        window.backgroundColor = NSColor(srgbRed: 16.0 / 255.0, green: 16.0 / 255.0, blue: 14.0 / 255.0, alpha: 1.0)
        window.hasShadow = true
    }
}
