#!/bin/bash
# Build, unit-test, and sign the self-contained standalone Android APK (`dist/MiniSkydive-Android.apk`)
# with bundled offline Silero VAD + SenseVoice-Small int8 + sherpa-onnx ARM64 JNI (zero runtime download).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="$ROOT/dist"
APK_OUT="$OUT_DIR/MiniSkydive-Android.apk"

TOOLCHAIN_DIR="${SKYDIVE_ANDROID_TOOLCHAIN:-$HOME/.cache/miniskydive-android-toolchain}"
CACHE_DIR="${SKYDIVE_BUILD_CACHE:-$HOME/.cache/miniskydive-build}"

if [ -d "$TOOLCHAIN_DIR/jdk17" ]; then
  export JAVA_HOME="$TOOLCHAIN_DIR/jdk17"
  export PATH="$JAVA_HOME/bin:$PATH"
fi
if [ -d "$TOOLCHAIN_DIR/android-sdk" ]; then
  export ANDROID_HOME="$TOOLCHAIN_DIR/android-sdk"
  export ANDROID_SDK_ROOT="$ANDROID_HOME"
fi

GRADLE_BIN="${GRADLE_BIN:-$TOOLCHAIN_DIR/gradle-8.7/bin/gradle}"
if ! command -v "$GRADLE_BIN" >/dev/null 2>&1; then
  GRADLE_BIN="gradle"
fi

mkdir -p "$OUT_DIR" "$CACHE_DIR" "$SCRIPT_DIR/app/libs" "$SCRIPT_DIR/app/src/main/assets/models/sensevoice" "$SCRIPT_DIR/keystore"

echo "==> Step 1/5: Staging sherpa-onnx 2.0.4 ARM64 AAR & offline SenseVoice-Small + Silero VAD models"
SHERPA_AAR="$CACHE_DIR/sherpa-onnx-static-link-onnxruntime-2.0.4.aar"
if [ ! -s "$SHERPA_AAR" ]; then
  echo "    Downloading sherpa-onnx-static-link-onnxruntime-2.0.4.aar ..."
  /usr/bin/curl -fL --retry 4 -x "${https_proxy:-http://127.0.0.1:7890}" \
    -o "$SHERPA_AAR.part" "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-static-link-onnxruntime-2.0.4.aar" \
    || /usr/bin/curl -fL --retry 4 \
    -o "$SHERPA_AAR.part" "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-static-link-onnxruntime-2.0.4.aar"
  mv "$SHERPA_AAR.part" "$SHERPA_AAR"
fi
cp "$SHERPA_AAR" "$SCRIPT_DIR/app/libs/sherpa-onnx-static-link-onnxruntime-2.0.4.aar"

# Stage Silero VAD ONNX
if [ -x "$ROOT/.venv/bin/python" ]; then
  SILERO_ONNX="$("$ROOT/.venv/bin/python" -c 'from skydive_agent.audio.vad import _locate_silero_onnx; print(_locate_silero_onnx())')"
  cp "$SILERO_ONNX" "$SCRIPT_DIR/app/src/main/assets/models/silero_vad.onnx"
fi

# Stage SenseVoice-Small int8 ONNX + tokens.txt
SENSEVOICE_CACHE="$HOME/Library/Application Support/Skydive-Agent/models/sensevoice"
BUILD_SV_CACHE="$CACHE_DIR/sensevoice"
mkdir -p "$BUILD_SV_CACHE"
for fname in tokens.txt model.int8.onnx; do
  if [ -s "$SENSEVOICE_CACHE/$fname" ]; then
    cp "$SENSEVOICE_CACHE/$fname" "$SCRIPT_DIR/app/src/main/assets/models/sensevoice/$fname"
  elif [ -s "$BUILD_SV_CACHE/$fname" ]; then
    cp "$BUILD_SV_CACHE/$fname" "$SCRIPT_DIR/app/src/main/assets/models/sensevoice/$fname"
  else
    echo "    Downloading SenseVoice-Small ($fname)..."
    /usr/bin/curl -fL --retry 3 -o "$BUILD_SV_CACHE/$fname.part" \
      "https://hf-mirror.com/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main/$fname"
    mv "$BUILD_SV_CACHE/$fname.part" "$BUILD_SV_CACHE/$fname"
    cp "$BUILD_SV_CACHE/$fname" "$SCRIPT_DIR/app/src/main/assets/models/sensevoice/$fname"
  fi
done

test -s "$SCRIPT_DIR/app/src/main/assets/models/silero_vad.onnx"
test -s "$SCRIPT_DIR/app/src/main/assets/models/sensevoice/model.int8.onnx"
test -s "$SCRIPT_DIR/app/src/main/assets/models/sensevoice/tokens.txt"

echo "==> Step 2/5: Ensuring Android V1/V2/V3 release signing keystore"
KS_FILE="$SCRIPT_DIR/keystore/miniskydive-release.jks"
if [ ! -s "$KS_FILE" ]; then
  keytool -genkeypair -v \
    -keystore "$KS_FILE" \
    -alias miniskydive \
    -keyalg RSA -keysize 2048 -validity 10000 \
    -storepass miniskydive -keypass miniskydive \
    -dname "CN=MiniSkydive, OU=OpenSource, O=MiG-NJU, L=Nanjing, ST=Jiangsu, C=CN"
fi

echo "==> Step 3/5: Running Android JUnit test suite"
(
  cd "$SCRIPT_DIR"
  "$GRADLE_BIN" --no-daemon testDebugUnitTest
)

echo "==> Step 4/5: Compiling & packaging signed Release APK"
(
  cd "$SCRIPT_DIR"
  "$GRADLE_BIN" --no-daemon assembleRelease
)

BUILT_APK="$SCRIPT_DIR/app/build/outputs/apk/release/app-release.apk"
cp "$BUILT_APK" "$APK_OUT"

echo "==> Step 5/5: Verifying APK signature & bundled offline speech models"
APKSIGNER="${ANDROID_HOME:-$TOOLCHAIN_DIR/android-sdk}/build-tools/34.0.0/apksigner"
if [ -x "$APKSIGNER" ]; then
  "$APKSIGNER" verify --verbose "$APK_OUT"
fi

# Assert bundled native ARM64 JNI + offline ONNX models exist inside the final signed APK
APK_TOC="$(unzip -l "$APK_OUT")"
grep -q "lib/arm64-v8a/libsherpa-onnx-jni.so" <<<"$APK_TOC"
grep -q "assets/models/silero_vad.onnx" <<<"$APK_TOC"
grep -q "assets/models/sensevoice/model.int8.onnx" <<<"$APK_TOC"
grep -q "assets/models/sensevoice/tokens.txt" <<<"$APK_TOC"

SIZE="$(du -h "$APK_OUT" | awk '{print $1}')"
SHA="$(shasum -a 256 "$APK_OUT" | awk '{print $1}')"
echo "==> Standalone Android APK ready: $APK_OUT ($SIZE)"
echo "    SHA-256: $SHA"
