#!/bin/bash
# 編譯純函式模組與斷言 runner 並執行；沒有 XCTest／SwiftPM，靠離開碼判斷成敗。

set -o pipefail

SDK_PATH=$(xcrun --show-sdk-path --sdk macosx 2>/dev/null)
if [ -z "$SDK_PATH" ]; then
  SDK_PATH="/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk"
fi

ARCH=$(uname -m)
BUILD_DIR=".test-build"
mkdir -p "$BUILD_DIR"

echo "🛠  編譯測試..."
swiftc \
  -sdk "$SDK_PATH" \
  -target "${ARCH}-apple-macos13.0" \
  -o "${BUILD_DIR}/run_tests" \
  LiveSetupConfig.swift \
  TranscriptFormatter.swift \
  WAVRecorder.swift \
  AudioChunker.swift \
  GeminiTranscribeService.swift \
  GeminiSummaryService.swift \
  Tests/main.swift

if [ $? -ne 0 ]; then
  echo "❌ 測試編譯失敗！"
  exit 1
fi

echo "🧪 執行測試..."
"${BUILD_DIR}/run_tests"
