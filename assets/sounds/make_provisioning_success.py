#!/usr/bin/env python3
"""Generates provisioning_success.wav: the short chime played when the device has joined a Wi-Fi network.

The sound is synthesised here (three sine notes, C5 E5 G5, each with a soft attack and an exponential
decay), so it is original and carries no third-party licence. 16-bit stereo, 48 kHz: the format of the
device's sound card, so `aplay -D default` plays it without conversion.

    python3 make_provisioning_success.py            # writes provisioning_success.wav next to this script

Owners can replace the installed copy with any WAV that `aplay` can play (see
docs/architecture/provisioning_and_hardening.md, step 4.6).
"""
import math
import struct
import wave
from pathlib import Path

RATE = 48000
NOTES = [(523.25, 0.00), (659.25, 0.16), (783.99, 0.32)]  # C5, E5, G5: frequency, start (s)
NOTE_LENGTH = 0.9   # seconds of each note, including its decay
TOTAL = NOTES[-1][1] + NOTE_LENGTH
PEAK = 0.45         # of full scale, so three overlapping notes cannot clip


def sample(t: float) -> float:
    value = 0.0
    for freq, start in NOTES:
        dt = t - start
        if dt < 0 or dt > NOTE_LENGTH:
            continue
        attack = min(1.0, dt / 0.006)
        decay = math.exp(-dt * 5.5)
        # a little second harmonic gives it a bell-like colour
        tone = math.sin(2 * math.pi * freq * dt) + 0.25 * math.sin(2 * math.pi * 2 * freq * dt)
        value += attack * decay * tone
    return value


def main() -> None:
    frames = int(TOTAL * RATE)
    raw = [sample(i / RATE) for i in range(frames)]
    scale = PEAK / max(abs(v) for v in raw)
    out = Path(__file__).with_name('provisioning_success.wav')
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
