#!/usr/bin/env python3
"""rollwin.py <video>: the window (T0 T1, video seconds) around the thinking step's first change, for framediff
--roll: from the first frame showing the bubble's tangerine mark (on the dark thread, not the home screen), the step
line (right of the mark) is compared with how it first looked; the window opens 0.2 s before the first frame that has
changed past half of the largest change in the next 2.5 s, and closes 0.8 s after it. It starts looking once the
bubble has finished coming in (the mark the same size for six frames)."""
import sys, subprocess, numpy as np
v = sys.argv[1]
W, H = 402, 874
p = subprocess.Popen(["ffmpeg", "-v", "fatal", "-i", v, "-vf", f"fps=60,scale={W}:{H}", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], stdout=subprocess.PIPE)
def d(x, y): return min(float(np.abs(x[max(0, k):len(x) + min(0, k)] - y[max(0, -k):len(y) + min(0, -k)]).mean()) for k in range(-4, 5))
i, seen, ref, ds, steady, last = 0, None, None, [], 0, -1
while True:
    b = p.stdout.read(W * H * 3)
    if len(b) < W * H * 3: break
    full = np.frombuffer(b, np.uint8).reshape(H, W, 3).astype(np.int16)
    lane = full[150:800, 16:60]
    mark = (lane[..., 0] > 190) & (lane[..., 1] > 90) & (lane[..., 1] < 190) & (lane[..., 2] < 110)
    t = i / 60; i += 1
    if full.mean() >= 40 or mark.sum() < 20: continue
    steady = steady + 1 if abs(int(mark.sum()) - last) < 4 else 0
    last = int(mark.sum())
    if seen is None and steady < 6: continue
    if seen is None: seen = t
    y = 150 + int(np.nonzero(mark.any(axis=1))[0].min())
    band = full[y - 2:y + 20, 60:390].mean(axis=2)
    if ref is None: ref = band
    ds.append((t, d(band, ref)))
    if t > seen + 2.5: break
p.kill()
top = max(x for _, x in ds)
t = next(t for t, x in ds if x > 0.5 * top)
print(f"{t - 0.2:.2f} {t + 0.8:.2f}")
