#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
sources=()
for source in Sources/BitChord/*.swift; do
  if [[ "$source" != *AppMain.swift ]]; then sources+=("$source"); fi
done
xcrun clang -std=gnu11 -O2 -target arm64-apple-macos14.0 -c Sources/AudioDSP/BitChordDSP.c -o .build/audio-dsp-checks.o
xcrun swiftc -swift-version 5 -parse-as-library -module-name BitChordParity \
  -I Sources/AudioDSP .build/audio-dsp-checks.o \
  -module-cache-path "$PWD/.build/module-cache" -target arm64-apple-macos14.0 \
  "${sources[@]}" Tests/BitChordParityProbe.swift Tests/SpotifyImportChecks.swift Tests/EqualizerChecks.swift Tests/LoudnessChecks.swift Tests/FragmentedAudioChecks.swift Tests/PlayerRegressionChecks.swift Tests/MusicMutationChecks.swift Tests/MusicSearchChecks.swift Tests/BackupChecks.swift Tests/ReplayChecks.swift -o .build/parity-probe
.build/parity-probe Tests/Fixtures/BitChord .build/parity-checks.json
