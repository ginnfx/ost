#!/bin/bash
# CI helper: fetch the pinned XcodeGen release, verify it, and put it on PATH.
set -euo pipefail

VERSION="2.49.1"
SHA256="85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b"
: "${RUNNER_TEMP:?run this inside GitHub Actions}"

ZIP="$RUNNER_TEMP/xcodegen.zip"
curl -fsSL "https://github.com/yonaskolb/XcodeGen/releases/download/${VERSION}/xcodegen.zip" -o "$ZIP"
echo "$SHA256  $ZIP" | shasum -a 256 -c -
unzip -q -o "$ZIP" -d "$RUNNER_TEMP"
echo "$RUNNER_TEMP/xcodegen/bin" >> "$GITHUB_PATH"
