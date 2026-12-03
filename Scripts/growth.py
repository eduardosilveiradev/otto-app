#!/usr/bin/env python3
"""growth.py <video> <y0 pt> <y1 pt>: per frame (the recorder's own times), the width of the lowest bubble on the left
(Otto's side) inside the band y0..y1 pt, its height, and whether it is tangerine (the dot) or grey, and how bright its
words are: for timing the dot opening into the dots and the reply growing out of them."""
import sys, subprocess, numpy as np
v, y0, y1 = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
S = 2; W, H = 402 * S, 874 * S
TS = [float(l.split(",")[0]) for l in subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v", "-show_entries",
      "frame=pts_time", "-of", "csv=p=0", v], capture_output=True, text=True).stdout.split() if l.strip()]
p = subprocess.Popen(["ffmpeg", "-v", "fatal", "-i", v, "-fps_mode", "passthrough", "-vf", f"scale={W}:{H}", "-pix_fmt", "rgb24",
                      "-f", "rawvideo", "-"], stdout=subprocess.PIPE)
i, last = 0, None
while True:
    b = p.stdout.read(W * H * 3)
    if len(b) < W * H * 3: break
    t = TS[i] if i < len(TS) else 0; i += 1
    c = np.frombuffer(b, np.uint8).reshape(H, W, 3).astype(np.int16)[int(y0 * S):int(y1 * S), :int(300 * S)]
    lum = c.mean(axis=2)
    on = lum > 12
    rows = np.nonzero(on[:, 10 * S:40 * S].mean(axis=1) > 0.5)[0]
    if len(rows) == 0: out = "none"
    else:
        # the lowest run of rows
        r1 = rows[-1]; r0 = r1
        while r0 - 1 in set(rows): r0 -= 1
        mid = (r0 + r1) // 2
        xs = np.nonzero(on[mid])[0]
        x1 = xs.max() if len(xs) else 0
        px = c[mid, 10 * S:30 * S].mean(axis=0)
        warm = px[0] > px[2] + 40
        words = float(lum[r0:r1, 20 * S:int(x1)].max()) if x1 > 20 * S else 0
        out = f"w {(x1) / S:6.1f} h {(r1 - r0) / S:5.1f} {'dot' if warm else 'grey'} words {words:5.0f}"
    if out != last: print(f"{t:7.3f} {out}")
    last = out
