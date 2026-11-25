#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -ne 2 ]]; then
  printf 'Usage: bash scripts/capture-iphone.sh IPHONE_DEVICE_ID APPLE_TEAM_ID\n' >&2
  printf 'Connect and unlock your iPhone, enable Developer Mode, and set up signing in Xcode first.\n' >&2
  exit 2
fi
device_id="$1"
team_id="$2"
output_dir="$PWD/shots/iphone-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$output_dir"
export_attachments() {
  if [[ -d "$output_dir/BitChord.xcresult" ]]; then
    if ! xcrun xcresulttool export attachments --path "$output_dir/BitChord.xcresult" \
      --output-path "$output_dir/images"; then
      python3 scripts/export-xcresult.py "$output_dir/BitChord.xcresult" "$output_dir/images" || true
    fi
  fi
}
trap export_attachments EXIT
xcodebuild test -project BitChord.xcodeproj -scheme BitChord -configuration Debug \
  -destination "platform=iOS,id=$device_id" -destination-timeout 30 \
  -derivedDataPath .build/iphone-screenshots \
  -resultBundlePath "$output_dir/BitChord.xcresult" \
  -only-testing:BitChordScreenshots DEVELOPMENT_TEAM="$team_id"
printf 'Physical iPhone screenshots and test results: %s\n' "$output_dir"
