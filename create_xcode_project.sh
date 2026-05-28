#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$PROJECT_DIR"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "XcodeGen is required. Install with: brew install xcodegen"
  exit 1
fi

xcodegen generate
echo "Generated UnderwaterCorrector.xcodeproj"
echo "Open with: open UnderwaterCorrector.xcodeproj"
