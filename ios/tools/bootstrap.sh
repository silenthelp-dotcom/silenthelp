#!/bin/bash
# Downloads XcodeGen 2.42.0 into ios/tools/bin and generates ios/SilentHelp.xcodeproj
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
BIN="$HERE/bin"
mkdir -p "$BIN"
if [ ! -x "$BIN/xcodegen/bin/xcodegen" ]; then
  curl -fsSL -o "$BIN/xcodegen.zip" https://github.com/yonaskolb/XcodeGen/releases/download/2.42.0/xcodegen.zip
  unzip -q -o "$BIN/xcodegen.zip" -d "$BIN"
fi
cd "$HERE/.."
"$BIN/xcodegen/bin/xcodegen" generate --spec project.yml
