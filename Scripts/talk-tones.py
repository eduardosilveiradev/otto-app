#!/usr/bin/env python3
"""talk-tones.py: makes talk mode's five sounds into Otto/Sounds/ (16-bit mono WAV, played as system sounds).

One voice for all five: a soft mallet, a sine with a little second and third harmonic that die away faster than the
note, so it starts round and ends pure. Notes come from one key (D major), so any two sounds sit well together.
Rising means Otto is turning to you, falling means it is letting go, as a voice assistant's cues do; the error
steps outside the key and down an octave. Every sound is under 0.4 s and fades to exact silence.

Retune here, run `python3 Scripts/talk-tones.py`, and commit the WAVs. Stdlib only.
"""
import math, os, struct, wave

RATE = 44_100
OUT = os.path.join(os.path.dirname(__file__), "..", "Otto", "Sounds")

# Hz, equal temperament.
D4, F4, D5, E5, FS5, A5 = 293.66, 349.23, 587.33, 659.26, 739.99, 880.00

# name: (peak, [(start s, Hz, ring s, level)])
TONES = {
    "talk-listening": (0.40, [(0.00, D5, 0.10, 1.0), (0.09, A5, 0.09, 0.9)]),     # talk opens: up a fifth
    "talk-heard":     (0.28, [(0.00, FS5, 0.06, 1.0), (0.06, E5, 0.06, 0.8)]),    # your turn's heard: a small step down
    "talk-reply":     (0.30, [(0.00, FS5, 0.05, 0.8), (0.05, A5, 0.06, 1.0)]),    # Otto's about to speak: a small step up
    "talk-ended":     (0.40, [(0.00, A5, 0.08, 0.9), (0.10, D5, 0.07, 1.0)]),     # talk closes: listening, reversed
    "talk-error":     (0.36, [(0.00, F4, 0.09, 1.0), (0.12, D4, 0.065, 1.0)]),    # didn't work: low, and out of the key
}


def note(t, hz, ring):
    """One mallet note at t seconds after its start: 8 ms raised-cosine attack, exponential ring."""
    if t < 0:
        return 0.0
    attack = 0.008
    env = 0.5 - 0.5 * math.cos(math.pi * t / attack) if t < attack else 1.0
    env *= math.exp(-t / ring)
    w = 2 * math.pi * hz * t
    # The overtones die three and five times faster: warm at the strike, then a plain sine.
    return env * (math.sin(w) + 0.22 * math.exp(-2 * t / ring) * math.sin(2 * w) + 0.06 * math.exp(-4 * t / ring) * math.sin(3 * w))


def render(peak, notes):
    # Four rings of the last note (down to 2%), capped under 0.4 s.
    length = min(0.38, max(s + 4 * ring for s, _, ring, _ in notes))
    n = int(length * RATE)
    xs = [sum(lv * note(i / RATE - s, hz, ring) for s, hz, ring, lv in notes) for i in range(n)]
    fade = int(0.06 * RATE)   # the last 60 ms ease to exact zero: no click at the end
    for i in range(fade):
        xs[n - 1 - i] *= 0.5 - 0.5 * math.cos(math.pi * i / fade)
    top = max(abs(x) for x in xs)
    return [x * peak / top for x in xs]


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    for name, (peak, notes) in TONES.items():
        xs = render(peak, notes)
        with wave.open(os.path.join(OUT, name + ".wav"), "wb") as f:
            f.setnchannels(1)
            f.setsampwidth(2)
            f.setframerate(RATE)
            f.writeframes(b"".join(struct.pack("<h", round(x * 32767)) for x in xs))
        print(f"{name}.wav  {len(xs) / RATE * 1000:.0f} ms  peak {20 * math.log10(peak):.1f} dBFS")
