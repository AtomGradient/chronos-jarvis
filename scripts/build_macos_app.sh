#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2026 AtomGradient. All rights reserved.
#
# Builds the local macOS MenuBar app bundle (./build/Jarvis.app) using ONLY
# the public SwiftPM ChronosKit v0.6.17 package and Apple system frameworks.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_OUT="${JARVIS_BUILD_DIR:-${ROOT_DIR}/build}"
APP_NAME="${JARVIS_APP_NAME:-Jarvis}"
BUNDLE_ID="${JARVIS_BUNDLE_ID:-com.atomgradient.chronos.jarvis}"
APP_BUNDLE="${BUILD_OUT}/${APP_NAME}.app"

SWIFT_BUILD_FLAGS=()
if swift build --help 2>&1 | grep -q -- '--build-system'; then
  SWIFT_BUILD_FLAGS+=(--build-system native)
fi

echo "[1/4] Building SwiftPM targets (chronos-jarvis-daemon + chronos-jarvis-menubar) against ChronosKit v0.6.17 ..."
(
  cd "$ROOT_DIR"
  swift build "${SWIFT_BUILD_FLAGS[@]+"${SWIFT_BUILD_FLAGS[@]}"}" -c release
)

BIN_DIR="$(cd "$ROOT_DIR" && swift build "${SWIFT_BUILD_FLAGS[@]+"${SWIFT_BUILD_FLAGS[@]}"}" -c release --show-bin-path)"

echo "[2/4] Compiling CoreAudio VoiceProcessingIO Barge-In Daemon & running ASan+UBSan self-tests ..."
mkdir -p "$BUILD_OUT"
clang++ -std=c++17 -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer -Wall -Wextra -Werror \
  "$ROOT_DIR/Native/jarvis_bargein_daemon.cpp" \
  -framework AudioToolbox -framework CoreAudio -framework ApplicationServices \
  -o "$BUILD_OUT/jarvis_bargein_daemon_asan"
"$BUILD_OUT/jarvis_bargein_daemon_asan" --self-test
rm -rf "$BUILD_OUT/jarvis_bargein_daemon_asan" "$BUILD_OUT/jarvis_bargein_daemon_asan.dSYM"

clang++ -std=c++17 -O3 -Wall -Wextra -Werror \
  "$ROOT_DIR/Native/jarvis_bargein_daemon.cpp" \
  -framework AudioToolbox -framework CoreAudio -framework ApplicationServices \
  -o "$BUILD_OUT/jarvis_bargein_daemon"
"$BUILD_OUT/jarvis_bargein_daemon" --self-test
"$BIN_DIR/chronos-jarvis-menubar" --self-test-ptt
"$BIN_DIR/chronos-jarvis-menubar" --self-test-launch-args

echo "[3/4] Assembling ${APP_BUNDLE} ..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_BUNDLE/Contents/Frameworks"
cp "$ROOT_DIR/macos_app/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier ${BUNDLE_ID}" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName ${APP_NAME}" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName ${APP_NAME}" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable ${APP_NAME}" "$APP_BUNDLE/Contents/Info.plist"

cp "$BIN_DIR/chronos-jarvis-menubar" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
cp "$BIN_DIR/chronos-jarvis-daemon" "$APP_BUNDLE/Contents/MacOS/chronos-jarvis-daemon"
cp "$BUILD_OUT/jarvis_bargein_daemon" "$APP_BUNDLE/Contents/MacOS/jarvis_bargein_daemon"
cp "$ROOT_DIR/Web/jarvis_hud.html" "$APP_BUNDLE/Contents/Resources/jarvis_hud.html"

# Copy SwiftPM-resolved ChronosLearnKit.framework & ChronosInferKit.framework into Contents/Frameworks
for fw in ChronosLearnKit.framework ChronosInferKit.framework; do
  if [[ -d "$BIN_DIR/$fw" ]]; then
    cp -R "$BIN_DIR/$fw" "$APP_BUNDLE/Contents/Frameworks/"
  fi
done
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BUNDLE/Contents/MacOS/chronos-jarvis-daemon" 2>/dev/null || true

echo "[4/4] Ad-hoc signing ${APP_BUNDLE} for local execution ..."
for fw in "$APP_BUNDLE/Contents/Frameworks/"*.framework; do
  [[ -d "$fw" ]] && codesign --force --sign - "$fw"
done
codesign --force --sign - --identifier "${BUNDLE_ID}.daemon" "$APP_BUNDLE/Contents/MacOS/chronos-jarvis-daemon"
codesign --force --sign - --identifier "${BUNDLE_ID}.bargein" "$APP_BUNDLE/Contents/MacOS/jarvis_bargein_daemon"
codesign --force --sign - --identifier "${BUNDLE_ID}" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
codesign --force --sign - --identifier "${BUNDLE_ID}" "$APP_BUNDLE"

echo "JARVIS_APP_BUNDLE_READY: ${APP_BUNDLE}"
