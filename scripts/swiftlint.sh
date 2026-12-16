#!/bin/bash
# Build phase «SwiftLint» таргета ZorkoOko: правила из .swiftlint.yml, замечания показываются в Xcode.
# Пропускается при SKIP_SWIFTLINT=1 или если SwiftLint не установлен (brew install swiftlint).
set -uo pipefail
[ "${SKIP_SWIFTLINT:-0}" = "1" ] && exit 0
SWIFTLINT="$(command -v swiftlint || echo /opt/homebrew/bin/swiftlint)"
if [ ! -x "$SWIFTLINT" ]; then
  echo "warning: SwiftLint не установлен: brew install swiftlint"
  exit 0
fi
cd "${SRCROOT:-$(dirname "$0")/..}" && "$SWIFTLINT" lint --quiet --config .swiftlint.yml
