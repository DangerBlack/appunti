#!/usr/bin/env bash
# Builds the sherpa-onnx iOS libraries (macOS + Xcode only) and fetches its Swift wrapper.
# sherpa-onnx does not publish an iOS build, so it is compiled from the tagged sources
# with its own build-ios.sh (CI caches the result; it takes ~20 minutes).
#
# Output (not committed):
#   ios/Frameworks/sherpa-onnx.xcframework   C API (static), module SherpaOnnxC
#   ios/Frameworks/onnxruntime.xcframework   ONNX Runtime (static)
#   ios/Appunti/Sherpa/SherpaOnnx.swift      Swift wrapper around the C API
#
# Usage: scripts/fetch-ios-deps.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="2.0.3"
OUT="$ROOT/ios/Frameworks"
SWIFT="$ROOT/ios/Appunti/Sherpa/SherpaOnnx.swift"

if [[ ! -d "$OUT/sherpa-onnx.xcframework" || ! -d "$OUT/onnxruntime.xcframework" ]]; then
  WORK="$(mktemp -d)"
  git clone --depth 1 --branch "v$VERSION" https://github.com/k2-fsa/sherpa-onnx.git "$WORK/sherpa-onnx"
  (cd "$WORK/sherpa-onnx" && ./build-ios.sh)
  mkdir -p "$OUT"
  rm -rf "$OUT/sherpa-onnx.xcframework" "$OUT/onnxruntime.xcframework"
  cp -R "$WORK/sherpa-onnx/build-ios/sherpa-onnx.xcframework" "$OUT/"
  cp -RL "$WORK/sherpa-onnx/build-ios/ios-onnxruntime/onnxruntime.xcframework" "$OUT/"
  rm -rf "$WORK"
fi

if [[ ! -s "$SWIFT" ]]; then
  mkdir -p "$(dirname "$SWIFT")"
  # The wrapper expects a bridging header; with the xcframework the C API is the module SherpaOnnxC.
  curl -fsSL "https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v$VERSION/swift-api-examples/SherpaOnnx.swift" \
    | sed 's/^#if SWIFT_PACKAGE$/#if true/' > "$SWIFT"
fi
ls "$OUT"
