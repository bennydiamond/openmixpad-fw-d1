#!/usr/bin/env python3
"""Generates improv_identify.wav: the 5-second chime played for BLE Improv Identify.

The sound is synthesised here (5 repeats of a bright three-note bell chime C6 E6 G6, spaced 1.0 s
apart), so it is original and carries no third-party licence. 16-bit stereo, 48 kHz: the format of
the device's sound card, so `aplay -D system` plays it without conversion.

    python3 make_improv_identify.py            # writes improv_identify.wav next to this script
"""
import math
import struct
import wave
from pathlib import Path

RATE = 48000
BASE_NOTES = [(1046.50, 0.00), (1318.51, 0.12), (1567.98, 0.24)]  # C6, E6, G6
REPEATS = 5
REPEAT_INTERVAL = 1.0
NOTE_LENGTH = 0.7
TOTAL = (REPEATS - 1) * REPEAT_INTERVAL + BASE_NOTES[-1][1] + NOTE_LENGTH
PEAK = 0.78

NOTES = [
    (freq, r * REPEAT_INTERVAL + offset)
    for r in range(REPEATS)
    for freq, offset in BASE_NOTES
]


def sample(t: float) -> float:
    value = 0.0
    for freq, start in NOTES:
        dt = t - start
        if dt < 0 or dt > NOTE_LENGTH:
            continue
        attack = min(1.0, dt / 0.005)
        decay = math.exp(-dt * 6.5)
        tone = math.sin(2 * math.pi * freq * dt) + 0.25 * math.sin(2 * math.pi * 2 * freq * dt)
        value += attack * decay * tone
    return value


def main() -> None:
    frames = int(TOTAL * RATE)
    raw = [sample(i / RATE) for i in range(frames)]
    scale = PEAK / max(abs(v) for v in raw)
    out = Path(__file__).with_name('improv_identify.wav')
    with wave.open(str(out), 'wb') as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(RATE)
        data = bytearray()
        for v in raw:
            s = int(max(-1.0, min(1.0, v * scale)) * 32767)
            data += struct.pack('<hh', s, s)
        w.writeframes(bytes(data))
    print(f'{out.name}: {TOTAL:.2f} s, {out.stat().st_size} bytes')


if __name__ == '__main__':
    main()
