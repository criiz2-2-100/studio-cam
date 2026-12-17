# Studio Cam

A small Mac app that shows your camera and records video with Logic Pro audio.
No virtual audio cables are needed. The sound comes directly from Logic Pro.

## Open the app

1. Open `dist/Studio Cam.app`.
2. On the first launch, macOS asks for camera access and System Audio Recording access. Allow both.
3. When the camera preview is on, press the round **Record** button (or `Command-R`).
4. Press it again to stop. The MP4 file is saved and shown in the bottom-right card.

Recordings are saved in `~/Movies/Studio Cam/`.
The file name is `Studio Cam yyyy-MM-dd at HH.mm.ss.mp4`.
Recordings with Logic Pro sound have H.264 video at 1080p and AAC stereo audio at 48 kHz.
If Logic Pro is not connected when you press Record, the file has video only.

## Use Logic Pro

- Start Logic Pro and play your project. Studio Cam captures sound only from Logic Pro.
- The pill at the top right shows the Logic Pro sound state: waiting, connecting, or connected.
- The small amber bars show the Logic Pro sound level.
- You can record without Logic Pro. The video still saves, but the file has no audio track.
- If Studio Cam cannot start the Logic Pro sound tap, the audio popover shows **Open Audio Settings**.
  Allow Studio Cam under Privacy & Security, Screen & System Audio Recording, then click **Try again**.
- If the sound is missing, click the audio pill and use **Open Audio Settings**.
  Turn on Studio Cam under Privacy & Security, Screen & System Audio Recording.
  Then click **Reconnect** in the app.

## Other controls

- The camera pill selects the camera and turns mirroring on or off.
- **Show Recordings in Finder** is in the Recording menu (`Shift-Command-O`).
- **Play** opens the last saved video. **Show** selects it in Finder.
- Closing the window while recording stops and saves the file first.

## Build from source

You need macOS 15 or later, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
xcodebuild -project StudioCam.xcodeproj -scheme StudioCam -configuration Release \
  -derivedDataPath build/DerivedDataRelease build CODE_SIGNING_ALLOWED=YES
```

The ad-hoc signed app is at `build/DerivedDataRelease/Build/Products/Release/Studio Cam.app`.
The copy in `dist/` was made with `ditto` from that build.
There is no Apple Developer team on this Mac, so the app is signed ad hoc, not notarised.
If you copy it to another Mac, right-click it and choose Open.

## Checks and test tools

- `Scripts/run-self-test.sh` builds and runs a synthetic recorder test.
  It checks MP4 writing, audio resampling, gap filling, video-only takes, and audio/video timing.
  It needs `ffprobe` and `ffmpeg`.
- `Scripts/build-tone-player.sh` builds `Scripts/tone-player.swift`, a small 440 Hz sound source,
  into `/tmp/studio-cam-research/TonePlayer.app`.
  Run that app, then open Studio Cam from a terminal with
  `STUDIOCAM_AUDIO_BUNDLE_ID=com.studiocam.toneplayer` to test the real system-audio tap
  when Logic Pro is not playing.
- The Debug and Release apps include an optional scripted live test, started with environment variables:
  `STUDIOCAM_AUTOTEST_OUT=/tmp/report.json` writes a JSON report and quits,
  `STUDIOCAM_AUTOTEST_WAIT` sets the wait time in seconds (default 25),
  and `STUDIOCAM_AUTOTEST_RECORD` sets the take length in seconds (default 4).
  It creates a real recording in `~/Movies/Studio Cam/`.

## How it works

- `StudioCam/Camera` uses AVFoundation to show the camera and get 1080p frames with host-clock timestamps.
- `StudioCam/Audio` uses a Core Audio process tap on Logic Pro (`com.apple.logic10`).
  It does not capture other apps or the microphone. A lock-free ring buffer carries stereo float audio.
- `StudioCam/Recording` writes H.264 video and AAC audio into one MP4 with `AVAssetWriter`.
  Both streams use host-clock time. The writer starts its session at the first camera frame,
  waits for that frame before it starts the audio track, fills short audio gaps with silence,
  and trims or resamples audio when needed.
- `StudioCam/UI` is a SwiftUI interface with AppKit preview hosting.

## Limits

- Studio Cam captures Logic Pro only, not system sound from other apps.
- The camera runs at 1080p and up to 30 frames per second, based on what the camera supports.
- The app is ad hoc signed. macOS may ask for permissions again after a rebuild.
