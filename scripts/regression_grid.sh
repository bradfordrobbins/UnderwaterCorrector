#!/bin/bash
# Renders RegressionImages/ through the editor pipeline on an iOS Simulator and
# opens the resulting contact sheet.
#
#   scripts/regression_grid.sh [output_dir] [simulator_name]
#
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

OUTPUT_DIR="${1:-$PROJECT_DIR/build/regression}"
SIMULATOR="${2:-iPad Air 13-inch (M4)}"
mkdir -p "$OUTPUT_DIR"

IMAGE_COUNT=$(find RegressionImages -maxdepth 1 -type f \
  \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.heic' \) | wc -l | tr -d ' ')
if [ "$IMAGE_COUNT" = "0" ]; then
  echo "No images in RegressionImages/. See RegressionImages/README.md." >&2
  exit 1
fi
echo "Rendering $IMAGE_COUNT image(s)…"

rm -rf "$OUTPUT_DIR/Regression.xcresult"

# TEST_RUNNER_ env vars are forwarded to the test process (minus the prefix).
TEST_RUNNER_UW_REGRESSION_OUTPUT="$OUTPUT_DIR" xcodebuild test \
  -project UnderwaterCorrector.xcodeproj \
  -scheme UnderwaterCorrector \
  -destination "platform=iOS Simulator,name=$SIMULATOR" \
  -only-testing:UnderwaterCorrectorTests/RegressionGridTests \
  -resultBundlePath "$OUTPUT_DIR/Regression.xcresult" \
  CODE_SIGNING_ALLOWED=NO \
  2>&1 | grep -E "RegressionGrid:|Test Case|error:|\*\* TEST" || true

echo "Grids written to $OUTPUT_DIR"
echo "Note: Vision subject masks are unavailable on the Simulator; the mask-overlay tile only appears when run on a device."
if [ -f "$OUTPUT_DIR/contact_sheet.png" ] && command -v open >/dev/null 2>&1; then
  open "$OUTPUT_DIR/contact_sheet.png"
fi
