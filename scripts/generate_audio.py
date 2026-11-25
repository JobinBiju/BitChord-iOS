#!/usr/bin/env python3
"""Create the original, offline instrumental previews. No external samples."""
from pathlib import Path
import math
import struct
import wave

ROOT = Path(__file__).resolve().parents[1] / 'Resources' / 'Audio'
TRACKS = ['first-light', 'weightless', 'after-hours', 'slow-motion', 'bloom', 'night-drive', 'daybreak', 'blue-hour']
RATE, DURATION = 22050, 36
for track, name in enumerate(TRACKS):
    target = ROOT / (name + '.wav')
    if target.exists():
        continue
    root = [48, 50, 45, 53, 55, 43, 52, 46][track]
    scale = [0, 4, 7, 11, 14, 11, 7, 4] if track % 2 == 0 else [0, 3, 7, 10, 14, 10, 7, 3]
    beat = [0.5, 0.6, 0.45, 0.75, 0.4, 0.375, 0.5, 0.66][track]
    data = bytearray()
    for i in range(RATE * DURATION):
        t = i / RATE
        step = int(t / beat)
        attack = (t % beat) / beat
        note = root + 12 + scale[step % len(scale)]
        freq = 440 * 2 ** ((note - 69) / 12)
        envelope = min(1, attack * 30) * math.exp(-attack * 4)
        melody = (math.sin(2 * math.pi * freq * t) + 0.15 * math.sin(4 * math.pi * freq * t)) * envelope * 0.17
        chord_root = root + [0, -5, -3, -7][int(t / 8) % 4]
        pad = 0
        for interval in (0, scale[1], 7):
            hz = 440 * 2 ** ((chord_root + interval - 69) / 12)
            pad += math.sin(2 * math.pi * hz * t) * (0.75 + 0.25 * math.sin(t * 0.7)) * 0.035
        fade = min(1, t / 1.2, (DURATION - t) / 2.5)
        sample = max(-1, min(1, (melody + pad) * fade))
        data.extend(struct.pack('<h', int(sample * 32767)))
    with wave.open(str(target), 'wb') as audio:
        audio.setnchannels(1)
        audio.setsampwidth(2)
        audio.setframerate(RATE)
        audio.writeframes(data)
    print('Created', target.name)
