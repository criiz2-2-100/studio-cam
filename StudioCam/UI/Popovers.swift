import SwiftUI

struct CameraPopover: View {
    @EnvironmentObject var model: StudioModel
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Camera")
                    .font(.studioSerif(20, weight: .semibold))
                    .foregroundStyle(StudioPalette.ink)
                Text("Pick the camera for the preview and your video.")
                    .font(.studioUI(12, weight: .regular))
                    .foregroundStyle(StudioPalette.inkMuted)
            }

            if model.cameraDevices.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "video.slash")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(StudioPalette.inkMuted)
                    Text("No cameras found.")
                        .font(.studioUI(12.5, weight: .medium))
                        .foregroundStyle(StudioPalette.inkMuted)
                }
                .padding(.vertical, 10)
            } else {
                VStack(spacing: 3) {
                    ForEach(model.cameraDevices) { device in
                        PopoverRowButton(
                            title: device.name,
                            subtitle: device.isBuiltIn ? "Built in" : "Connected camera",
                            systemImage: device.isBuiltIn ? "laptopcomputer" : "video",
                            selected: device.id == model.selectedCameraID
                        ) {
                            model.selectCamera(id: device.id)
                        }
                    }
                }
            }

            Divider().overlay(StudioPalette.hairline)

            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mirror camera")
                        .font(.studioUI(12.5, weight: .semibold))
                        .foregroundStyle(StudioPalette.ink)
                    Text("Match the preview to a mirror.")
                        .font(.studioUI(11, weight: .regular))
                        .foregroundStyle(StudioPalette.inkFaint)
                }
                Spacer(minLength: 8)
                Toggle(
                    "",
                    isOn: Binding(
                        get: { model.cameraMirrored },
                        set: { model.setMirrored($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(StudioPalette.coral)
                .disabled(model.recordingPhase != .idle || !model.canMirror)
            }

            if model.recordingPhase != .idle {
                Text("Stop recording to change the camera.")
                    .font(.studioUI(11, weight: .medium))
                    .foregroundStyle(StudioPalette.amber)
            }
        }
        .padding(18)
        .frame(width: 318)
        .background(StudioPalette.surface)
    }
}

struct AudioPopover: View {
    @EnvironmentObject var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .center, spacing: 10) {
                Text("Sound from Logic Pro")
                    .font(.studioSerif(20, weight: .semibold))
                    .foregroundStyle(StudioPalette.ink)
                Spacer(minLength: 6)
                statusChip
            }

            Text("Studio Cam listens to Logic Pro directly. Keep using your speakers or headphones as usual.")
                .font(.studioUI(12, weight: .regular))
                .foregroundStyle(StudioPalette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)

            AudioLevelMeter(level: model.audioLevel, connected: model.audioStatus.isConnected)

            statusSection

            Divider().overlay(StudioPalette.hairline)

            VStack(alignment: .leading, spacing: 8) {
                Text("No sound when Logic plays?")
                    .font(.studioUI(12.5, weight: .semibold))
                    .foregroundStyle(StudioPalette.ink)
                Text("Allow Studio Cam in System Settings under Privacy & Security, then Screen & System Audio Recording. Look under System Audio Recording Only. Reopen Studio Cam after you allow it.")
                    .font(.studioUI(11.5, weight: .regular))
                    .foregroundStyle(StudioPalette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(1.5)
                HStack(spacing: 8) {
                    StudioActionButton("Open Audio Settings", systemImage: "gearshape", compact: true) {
                        model.openAudioPrivacySettings()
                    }
                    StudioActionButton("Reconnect", systemImage: "arrow.clockwise", kind: .ghost, compact: true) {
                        model.retryAudio()
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 376)
        .background(StudioPalette.surface)
    }

    private var statusChip: some View {
        let (label, color): (String, Color) = {
            switch model.audioStatus {
            case .connected: return ("Live", StudioPalette.mint)
            case .connecting: return ("Connecting", StudioPalette.amber)
            case .waitingForLogic: return ("Waiting", StudioPalette.inkFaint)
            case .failed: return ("Not connected", StudioPalette.coral)
            }
        }()
        return HStack(spacing: 6) {
            StatusDot(color: color, pulsing: model.audioStatus == .connecting, size: 6.5)
            Text(label)
                .font(.studioUI(11, weight: .semibold))
                .foregroundStyle(StudioPalette.ink)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(StudioPalette.raised))
        .overlay(Capsule().stroke(StudioPalette.hairline, lineWidth: 1))
    }

    @ViewBuilder
    private var statusSection: some View {
        switch model.audioStatus {
        case .connected(let rate):
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    StatusDot(color: StudioPalette.mint, size: 7)
                    Text("Connected to Logic Pro")
                        .font(.studioUI(12.5, weight: .semibold))
                        .foregroundStyle(StudioPalette.ink)
                    Spacer(minLength: 4)
                    Text(String(format: "%.0f Hz · Stereo", rate))
                        .font(.studioMono(10.5, weight: .medium))
                        .foregroundStyle(StudioPalette.inkFaint)
                }
                Text("Press Play in Logic Pro. The meter above moves when sound arrives.")
                    .font(.studioUI(11.5, weight: .regular))
                    .foregroundStyle(StudioPalette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .waitingForLogic:
            VStack(alignment: .leading, spacing: 9) {
                Text(
                    model.logicAppRunning
                        ? "Logic Pro is open, but it has not started audio yet. Press Play in Logic Pro and Studio Cam will connect."
                        : "Open Logic Pro and press Play. Studio Cam will connect on its own."
                )
                .font(.studioUI(12, weight: .regular))
                .foregroundStyle(StudioPalette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)

                if !model.logicAppRunning {
                    StudioActionButton("Open Logic Pro", systemImage: "music.note", compact: true) {
                        model.openLogicPro()
                    }
                }
            }

        case .connecting:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(StudioPalette.amber)
                Text("Connecting to Logic Pro…")
                    .font(.studioUI(12.5, weight: .medium))
                    .foregroundStyle(StudioPalette.ink)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)

        case .failed(let message):
            VStack(alignment: .leading, spacing: 9) {
                Text(message)
                    .font(.studioUI(12, weight: .medium))
                    .foregroundStyle(StudioPalette.danger)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    StudioActionButton("Try again", systemImage: "arrow.clockwise", compact: true) {
                        model.retryAudio()
                    }
                    StudioActionButton("Open Audio Settings", systemImage: "gearshape", kind: .ghost, compact: true) {
                        model.openAudioPrivacySettings()
                    }
                }
            }
        }
    }
}
