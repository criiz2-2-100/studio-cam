import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: StudioModel
    @State private var showCameraPopover = false
    @State private var showAudioPopover = false

    var body: some View {
        ZStack(alignment: .top) {
            StudioBackground()

            VStack(spacing: 0) {
                HeaderView(
                    showCameraPopover: $showCameraPopover,
                    showAudioPopover: $showAudioPopover
                )

                PreviewStage()
                    .padding(.horizontal, 30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                ControlDock()
                    .padding(.horizontal, 30)
                    .padding(.top, 10)
                    .padding(.bottom, 16)
            }

            if let notice = model.notice {
                NoticeBanner(message: notice.message) {
                    model.dismissNotice()
                }
                .padding(.top, 72)
                .padding(.horizontal, 24)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(5)
            }
        }
        .background(WindowConfigurator())
        .preferredColorScheme(.dark)
        .animation(.easeOut(duration: 0.2), value: model.notice?.id)
        .onAppear {
            model.start()
        }
    }
}

// MARK: - Header

private struct HeaderView: View {
    @Binding var showCameraPopover: Bool
    @Binding var showAudioPopover: Bool

    var body: some View {
        HStack(spacing: 11) {
            BrandMark(size: 36)
            VStack(alignment: .leading, spacing: 0) {
                Text("Studio Cam")
                    .font(.studioSerif(22, weight: .semibold))
                    .foregroundStyle(StudioPalette.ink)
                Text("Camera + Logic Pro sound")
                    .font(.studioUI(11.5, weight: .medium))
                    .foregroundStyle(StudioPalette.inkMuted)
            }
            .fixedSize()

            Spacer(minLength: 12)

            CameraPillButton(isPresented: $showCameraPopover)
            AudioPillButton(isPresented: $showAudioPopover)
        }
        .padding(.leading, 84)
        .padding(.trailing, 30)
        .padding(.top, 15)
        .padding(.bottom, 10)
    }
}

private struct CameraPillButton: View {
    @EnvironmentObject private var model: StudioModel
    @Binding var isPresented: Bool
    @State private var hovering = false

    private var isRunning: Bool {
        model.cameraState == .running
    }

    private var title: String {
        if isRunning, let name = model.selectedCameraName {
            return name
        }
        switch model.cameraState {
        case .denied: return "Camera is off"
        case .noCamera: return "No camera"
        case .requestingPermission, .idle: return "Camera access"
        case .starting: return "Starting camera…"
        case .failed: return "Camera error"
        case .running: return "Camera"
        }
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isRunning ? "video.fill" : "video.slash")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isRunning ? StudioPalette.ink : StudioPalette.inkMuted)
                    .frame(width: 15)
                Text(title)
                    .font(.studioUI(12.5, weight: .medium))
                    .foregroundStyle(StudioPalette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 150, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(StudioPalette.inkFaint)
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(
                Capsule(style: .continuous)
                    .fill(hovering || isPresented ? StudioPalette.raisedHover : StudioPalette.raised)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(isPresented ? StudioPalette.ink.opacity(0.28) : StudioPalette.hairline, lineWidth: 1)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(model.recordingPhase != .idle)
        .opacity(model.recordingPhase == .idle ? 1 : 0.62)
        .help(model.recordingPhase == .idle ? "Choose a camera" : "Stop recording to change the camera")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            CameraPopover(isPresented: $isPresented)
                .environmentObject(model)
                .preferredColorScheme(.dark)
        }
    }
}

private struct AudioPillButton: View {
    @EnvironmentObject private var model: StudioModel
    @Binding var isPresented: Bool
    @State private var hovering = false

    private var title: String {
        switch model.audioStatus {
        case .connected: return "Logic Pro"
        case .waitingForLogic: return "Waiting for Logic"
        case .connecting: return "Connecting…"
        case .failed: return "Audio unavailable"
        }
    }

    private var borderColor: Color {
        if isPresented { return StudioPalette.ink.opacity(0.28) }
        if model.audioStatus.isConnected { return StudioPalette.amber.opacity(hovering ? 0.55 : 0.3) }
        return StudioPalette.hairline
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 8) {
                leadingIcon
                Text(title)
                    .font(.studioUI(12.5, weight: .medium))
                    .foregroundStyle(StudioPalette.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(StudioPalette.inkFaint)
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(
                Capsule(style: .continuous)
                    .fill(hovering || isPresented ? StudioPalette.raisedHover : StudioPalette.raised)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(borderColor, lineWidth: 1)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Logic Pro sound")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            AudioPopover()
                .environmentObject(model)
                .preferredColorScheme(.dark)
        }
    }

    @ViewBuilder
    private var leadingIcon: some View {
        switch model.audioStatus {
        case .connected:
            MiniLevelBars(level: model.audioLevel, color: StudioPalette.amber, idleOpacity: 0.42)
        case .connecting:
            MiniLevelBars(level: 0.08, color: StudioPalette.amber, idleOpacity: 0.5)
        case .waitingForLogic:
            Image(systemName: "waveform")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(StudioPalette.inkMuted)
                .frame(width: 16, height: 18)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(StudioPalette.coral)
                .frame(width: 16, height: 18)
        }
    }
}

// MARK: - Preview

private struct PreviewStage: View {
    @EnvironmentObject private var model: StudioModel

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, min(proxy.size.width, proxy.size.height * 16.0 / 9.0))
            let height = width * 9.0 / 16.0

            ZStack {
                CameraPreviewView(session: model.camera.session, mirrored: model.cameraMirrored)
                    .opacity(model.cameraState == .running ? 1 : 0)

                if model.cameraState != .running {
                    CameraStateOverlay(state: model.cameraState)
                        .transition(.opacity)
                }

                if model.isRecording {
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .stroke(
                            StudioPalette.coral.opacity(model.recordingPhase == .stopping ? 0.5 : 0.95),
                            lineWidth: 2
                        )
                        .allowsHitTesting(false)
                }
            }
            .frame(width: width, height: height)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(alignment: .topLeading) {
                if model.isRecording {
                    RecordingBadge(
                        elapsed: model.recordingElapsed,
                        stopping: model.recordingPhase == .stopping
                    )
                    .padding(18)
                }
            }
            .overlay(alignment: .topTrailing) {
                if model.isRecording, !model.audioStatus.isConnected {
                    SilentWarningBadge()
                        .padding(18)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .stroke(Color.white.opacity(0.09), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.45), radius: 28, x: 0, y: 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.2), value: model.cameraState)
        }
    }
}

private struct CameraStateOverlay: View {
    @EnvironmentObject private var model: StudioModel
    let state: CameraState

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: 0x211D18), Color(hex: 0x100F0D)],
                startPoint: .top,
                endPoint: .bottom
            )
            Circle()
                .fill(StudioPalette.amber.opacity(0.055))
                .frame(width: 440, height: 440)
                .blur(radius: 50)
                .offset(x: 170, y: -150)

            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .requestingPermission, .idle:
            message(
                icon: nil,
                spinner: true,
                title: "Waiting for camera access",
                text: "Click Allow in the macOS prompt so Studio Cam can show your camera.",
                buttons: { EmptyView() }
            )
        case .starting:
            message(
                icon: nil,
                spinner: true,
                title: "Starting camera",
                text: "Getting your camera ready…",
                buttons: { EmptyView() }
            )
        case .denied:
            message(
                icon: "video.slash",
                title: "Camera access is off",
                text: "Turn on Studio Cam in System Settings under Privacy & Security, then Camera.",
                buttons: {
                    HStack(spacing: 8) {
                        StudioActionButton("Open Camera Settings", systemImage: "gearshape", kind: .primary) {
                            model.openCameraSettings()
                        }
                        StudioActionButton("Check again", systemImage: "arrow.clockwise") {
                            model.checkCameraAgain()
                        }
                    }
                }
            )
        case .noCamera:
            message(
                icon: "video.slash",
                title: "No camera found",
                text: "Connect a camera and Studio Cam will pick it up. You can also check again.",
                buttons: {
                    StudioActionButton("Check again", systemImage: "arrow.clockwise", kind: .primary) {
                        model.checkCameraAgain()
                    }
                }
            )
        case .failed(let text):
            message(
                icon: "exclamationmark.triangle",
                title: "Camera did not start",
                text: text,
                buttons: {
                    HStack(spacing: 8) {
                        StudioActionButton("Try again", systemImage: "arrow.clockwise", kind: .primary) {
                            model.checkCameraAgain()
                        }
                        StudioActionButton("Camera settings", systemImage: "gearshape") {
                            model.openCameraSettings()
                        }
                    }
                }
            )
        case .running:
            EmptyView()
        }
    }

    private func message<Buttons: View>(
        icon: String?,
        spinner: Bool = false,
        title: String,
        text: String,
        @ViewBuilder buttons: () -> Buttons
    ) -> some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(StudioPalette.raised)
                    .frame(width: 62, height: 62)
                    .overlay(Circle().stroke(StudioPalette.hairline, lineWidth: 1))
                if spinner {
                    ProgressView()
                        .controlSize(.small)
                        .tint(StudioPalette.amber)
                } else if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(StudioPalette.amber)
                }
            }

            VStack(spacing: 6) {
                Text(title)
                    .font(.studioSerif(25, weight: .semibold))
                    .foregroundStyle(StudioPalette.ink)
                Text(text)
                    .font(.studioUI(13, weight: .regular))
                    .foregroundStyle(StudioPalette.inkMuted)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .frame(maxWidth: 410)
            }

            buttons()
                .padding(.top, 3)
        }
        .padding(28)
    }
}

// MARK: - Dock

private struct ControlDock: View {
    var body: some View {
        ZStack {
            HStack(spacing: 12) {
                RecordingsFolderButton()
                    .frame(width: 196, alignment: .leading)
                Spacer(minLength: 0)
                RightDockSlot()
                    .frame(width: 310, alignment: .trailing)
            }

            RecordControlCluster()
        }
        .frame(height: 132)
    }
}

private struct RecordControlCluster: View {
    @EnvironmentObject private var model: StudioModel

    private var primaryLabel: String {
        switch model.recordingPhase {
        case .idle: return "Record"
        case .starting: return "Starting…"
        case .recording: return "Stop & save"
        case .stopping: return "Saving…"
        }
    }

    private var labelColor: Color {
        switch model.recordingPhase {
        case .recording: return StudioPalette.coral
        case .stopping: return StudioPalette.amber
        case .idle, .starting: return StudioPalette.inkMuted
        }
    }

    private var hint: String {
        switch model.recordingPhase {
        case .idle:
            if model.cameraState != .running { return "Camera is not ready" }
            if !model.audioStatus.isConnected { return "Video only — Logic Pro isn't connected" }
            return ""
        case .starting:
            return "Getting the recorder ready"
        case .recording:
            return model.audioStatus.isConnected
                ? "Logic Pro sound is recording live"
                : "Video only — no Logic audio"
        case .stopping:
            return "Finishing your video…"
        }
    }

    private var hintColor: Color {
        switch model.recordingPhase {
        case .recording:
            return model.audioStatus.isConnected ? StudioPalette.inkFaint : StudioPalette.amber
        case .stopping:
            return StudioPalette.amber
        case .idle:
            if model.cameraState == .running, !model.audioStatus.isConnected { return StudioPalette.amber }
            return StudioPalette.inkFaint
        case .starting:
            return StudioPalette.inkFaint
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            RecordButton(
                phase: model.recordingPhase,
                canStart: model.canStartRecording
            ) {
                model.toggleRecording()
            }

            Text(primaryLabel)
                .font(.studioUI(12.5, weight: .semibold))
                .foregroundStyle(labelColor)
                .padding(.top, -2)

            Text(hint)
                .font(.studioUI(11, weight: .medium))
                .foregroundStyle(hintColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.top, 3)
                .frame(height: 16)
        }
        .frame(maxWidth: 284)
    }
}

private struct RecordingsFolderButton: View {
    @EnvironmentObject private var model: StudioModel
    @State private var hovering = false

    var body: some View {
        Button {
            model.showRecordingsFolder()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(StudioPalette.amber)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(StudioPalette.raised))
                    .overlay(Circle().stroke(StudioPalette.hairline, lineWidth: 1))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Recordings")
                        .font(.studioUI(11, weight: .medium))
                        .foregroundStyle(StudioPalette.inkFaint)
                    Text("Movies / Studio Cam")
                        .font(.studioUI(12, weight: .semibold))
                        .foregroundStyle(hovering ? StudioPalette.ink : StudioPalette.ink.opacity(0.9))
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                }
                Spacer(minLength: 0)
            }
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(hovering ? StudioPalette.raised.opacity(0.65) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.14), value: hovering)
        .help("Open the recordings folder")
    }
}

private struct RightDockSlot: View {
    @EnvironmentObject private var model: StudioModel

    var body: some View {
        if let take = model.lastSaved, model.recordingPhase == .idle {
            SavedTakeCard(take: take)
        } else if model.isRecording {
            RecordingAudioBadge()
        } else if model.canStartRecording {
            KeyHint()
        } else {
            EmptyView()
        }
    }
}

private struct SavedTakeCard: View {
    @EnvironmentObject private var model: StudioModel
    let take: SavedTake

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(StudioPalette.mint.opacity(0.14))
                    .frame(width: 28, height: 28)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(StudioPalette.mint)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("Saved · \(Timecode.string(take.duration))")
                    .font(.studioUI(11.5, weight: .semibold))
                    .foregroundStyle(StudioPalette.ink)
                    .lineLimit(1)
                Text(take.hasAudio ? take.fileName : "\(take.fileName) · no audio")
                    .font(.studioUI(10.5, weight: .medium))
                    .foregroundStyle(StudioPalette.inkMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(take.fileName)
            }
            .frame(maxWidth: 104, alignment: .leading)

            Spacer(minLength: 0)

            StudioActionButton("Play", systemImage: "play.fill", compact: true) {
                model.playSavedTake(take)
            }
            StudioActionButton("Show", systemImage: "folder", compact: true) {
                model.showSavedTake(take)
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(StudioPalette.raised.opacity(0.86))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(StudioPalette.hairline, lineWidth: 1)
        )
    }
}

private struct RecordingAudioBadge: View {
    @EnvironmentObject private var model: StudioModel

    var body: some View {
        if model.audioStatus.isConnected {
            HStack(spacing: 9) {
                MiniLevelBars(level: model.audioLevel, color: StudioPalette.amber, idleOpacity: 0.45)
                Text("Logic Pro sound is live")
                    .font(.studioUI(11.5, weight: .medium))
                    .foregroundStyle(StudioPalette.inkMuted)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Capsule().fill(StudioPalette.raised.opacity(0.7)))
            .overlay(Capsule().stroke(StudioPalette.hairline, lineWidth: 1))
        } else {
            HStack(spacing: 7) {
                Image(systemName: "speaker.slash.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("Video only — no Logic audio")
                    .font(.studioUI(11.5, weight: .medium))
            }
            .foregroundStyle(StudioPalette.amber)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Capsule().fill(StudioPalette.amber.opacity(0.08)))
            .overlay(Capsule().stroke(StudioPalette.amber.opacity(0.26), lineWidth: 1))
        }
    }
}
