#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache build/BitChord.app/Contents/MacOS build/BitChord.app/Contents/Resources
python3 scripts/generate_audio.py
cp -R Resources/Audio build/BitChord.app/Contents/Resources/
cp -R Tests/Fixtures build/BitChord.app/Contents/Resources/
cp LICENSE build/BitChord.app/Contents/Resources/LICENSE.txt
cp Resources/BitChord.icns build/BitChord.app/Contents/Resources/BitChord.icns
cp Resources/macOS-Info.plist build/BitChord.app/Contents/Info.plist
xcrun clang -std=gnu11 -O2 -target arm64-apple-macos14.0 -c Sources/AudioDSP/BitChordDSP.c -o .build/audio-dsp.o
xcrun swiftc -swift-version 5 -O -parse-as-library -module-name BitChord \
  -I Sources/AudioDSP .build/audio-dsp.o \
  -module-cache-path "$PWD/.build/module-cache" \
  -target arm64-apple-macos14.0 Sources/BitChord/*.swift \
  -o build/BitChord.app/Contents/MacOS/BitChord
# A certificate-backed designated requirement stays stable across rebuilds.
# An ad-hoc signature is tied to the executable hash and loses Keychain access
# after every update. Override only for an explicitly disposable preview.
signing_identity="${BITCHORD_SIGNING_IDENTITY:-Apple Development}"
codesign --force --sign "$signing_identity" build/BitChord.app >/dev/null
printf 'Built %s/build/BitChord.app\n' "$PWD"
