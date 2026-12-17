#!/bin/bash
# Tests RecordingWriter with synthetic camera + audio input, then checks the MP4 files.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="/tmp/studio-cam-research"
mkdir -p "$TMP"
cp "$ROOT/Scripts/self-test-main.swift" "$TMP/main.swift"

ARCH="$(uname -m)"
swiftc -O -target "${ARCH}-apple-macosx15.0" \
  "$ROOT/StudioCam/Support/TimeUtils.swift" \
  "$ROOT/StudioCam/Audio/AudioTypes.swift" \
  "$ROOT/StudioCam/Recording/RecordingWriter.swift" \
  "$TMP/main.swift" \
  -framework AVFoundation -framework CoreMedia -framework CoreVideo \
  -framework CoreAudio -framework AudioToolbox -framework Accelerate \
  -o "$TMP/writer_test"

for mode in av resample gap video; do
  echo "--- $mode ---"
  "$TMP/writer_test" "$mode"
done

for file in test-av.mp4 test-resample.mp4 test-gap.mp4 test-video-only.mp4; do
  echo "== $file =="
  ffprobe -v error \
    -show_entries stream=index,codec_name,codec_type,width,height,sample_rate,channels,duration,start_time,nb_frames \
    -of default=noprint_wrappers=1 "$TMP/$file"
done

for file in test-av.mp4 test-resample.mp4 test-gap.mp4; do
  echo "== $file sync =="
  echo "video flash times:"
  ffmpeg -hide_banner -i "$TMP/$file" -vf "select='gt(scene,0.2)',metadata=print" -an -f null - 2>&1 \
    | grep -E "pts_time" | sed 's/.*pts_time:/  picture change at /' | head -4
  echo "audio tone times:"
  ffmpeg -hide_banner -i "$TMP/$file" -af "silencedetect=noise=-35dB:d=0.05" -vn -f null - 2>&1 \
    | grep -E "silence_(start|end)" | sed 's/.*silence_/  silence_/' | head -6
done
