#!/usr/bin/env python3
"""framediff.py <video> [--top PT] [--series] [--roll T0 T1]
For the scroll lab's recordings (Otto/ScrollLab.swift, `-scrollCase <case>` recorded with `simctl io recordVideo`).
Diffs a screen recording frame by frame (every frame the recorder kept, at its own time; 2 px per pt) and lists
every move that isn't the thread sliding as one body:
  against  a bubble moving against the rest of the thread (both its edges, the same way, past 1 pt)
  bob      a slide that turns back on itself (the thread going one way, then the other, within one motion)
  drift    a creep that doesn't die away (the last steps of a motion not shrinking)
  stray    a whole motion of 0.5 to 4 pt (nothing in the app means to move the thread that little)
  jump     a frame far out of line with both neighbours, by speed
  composer the composer's row moving less than 100 pt in one motion (the keyboard moves it hundreds), or turning back
  hitch    (not counted) a frame more than 50 ms after the last while the thread moves: the app stalled
Bubbles are the non-black runs in two lanes (Otto's on the left, yours on the right); the composer is the add
button's circle. Dark mode, iPhone at 402 pt wide. Starts once the app is up: the composer found and still for 0.5 s.
--roll T0 T1: also counts the frames between T0 and T1 s whose step line (the band right of the thinking bubble's
tangerine mark, found in each frame, so the thread may slide) differs from both the window's first and last: the
letters seen mid-roll. A step that changes in one frame has none."""
import sys, subprocess, numpy as np

args = sys.argv[1:]
video = args[0]
TOP = float(args[args.index("--top") + 1]) if "--top" in args else 160
ROLL = [float(x) for x in args[args.index("--roll") + 1:args.index("--roll") + 3]] if "--roll" in args else None
S = 2                       # px per pt
W, H = 402 * S, 874 * S
TS = [float(l.split(",")[0]) for l in subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v", "-show_entries",
      "frame=pts_time", "-of", "csv=p=0", video], capture_output=True, text=True).stdout.split() if l.strip()]
ff = subprocess.Popen(["ffmpeg", "-v", "fatal", "-i", video, "-fps_mode", "passthrough", "-vf", f"scale={W}:{H},format=gray",
                       "-f", "rawvideo", "-"], stdout=subprocess.PIPE)

def frames():
    n = W * H
    while True:
        b = ff.stdout.read(n)
        if len(b) < n: return
        yield np.frombuffer(b, np.uint8).reshape(H, W).astype(np.float32)

def runs(col, lo, hi, thresh=10, minlen=14 * S):
    """Non-black runs of a lane's profile between lo and hi (px), as (top, bottom) px."""
    on = col > thresh
    out, start = [], None
    for y in range(lo, hi):
        if on[y] and start is None: start = y
        if (not on[y] or y == hi - 1) and start is not None:
            if y - start >= minlen: out.append((start, y))
            start = None
    return out

def shift(prev, cur, lo, hi, span=60 * S):
    """How far the band lo..hi moved down from prev to cur, sub-pixel (px)."""
    ref = prev[lo:hi]
    best, bs, errs = None, 0, {}
    for s in range(-span, span + 1):
        if lo + s < 0 or hi + s > len(cur): continue
        e = float(((cur[lo + s:hi + s] - ref) ** 2).mean()); errs[s] = e
        if best is None or e < best: best, bs = e, s
    em, e0, ep = errs.get(bs - 1), errs.get(bs), errs.get(bs + 1)
    frac = 0.5 * (em - ep) / (em - 2 * e0 + ep) if em is not None and ep is not None and em - 2 * e0 + ep > 0 else 0
    return bs + frac

findings, series, comp, kb = [], [], [], []   # series: (t, shift pt, dt); comp, kb: (t, top pt or None)
prev = prevL = prevR = None
roll, up, lastc, since = [], None, None, None
for i, f in enumerate(frames()):
    t = TS[i] if i < len(TS) else TS[-1]
    # The add button's circle: the lowest 34-50 pt run in its lane, low on the screen; the keyboard, a tall run under it.
    pr = runs(f[:, 22 * S:50 * S].mean(axis=1), 300 * S, H - 2, thresh=12)
    # The button has the thread's black just left of it; a keyboard's keys run to the screen's edge.
    btn = [r for r in pr if 34 * S <= r[1] - r[0] <= 50 * S and f[r[0]:r[1], 3 * S:12 * S].mean() < 8]
    tall = [r for r in pr if r[1] - r[0] > 150 * S]
    ctop = btn[-1][0] / S if btn else None
    ktop = tall[-1][0] / S if tall else None
    if up is None:
        if ctop is None or ctop != lastc: since = t
        lastc = ctop
        if ctop is None or t - since < 0.5: continue
        up = t
    comp.append((t, ctop)); kb.append((t, ktop))
    bottom = int(((ctop or 820) - 64) * S)   # above the composer's row and anything over it (the helpers capsule)
    lo = int(TOP * S)
    prof = f[:, 16 * S:386 * S].mean(axis=1)
    L = runs(f[:, 24 * S:44 * S].mean(axis=1), lo, bottom)
    R = runs(f[:, 360 * S:380 * S].mean(axis=1), lo, bottom)
    if prev is not None and bottom - lo > 80 * S:
        s = shift(prev, prof, lo + 20 * S, bottom - 20 * S)
        # The thread's own move: the median of its whole bubbles' moves when there are three or more (one bubble moving
        # on its own, a sent one rising, mustn't drag the estimate); the band's match otherwise.
        moves = []
        for before, now in ((prevL, L), (prevR, R)):
            for (a, b) in before:
                if a <= lo + 2 or b >= bottom - 2: continue
                near = [(x, y) for (x, y) in now if abs((x - a) - (y - b)) < 1.5 * S and abs(x - a - s) < 20 * S]
                if near: x, y = min(near, key=lambda r: abs(r[0] - a - s)); moves.append(x - a)
        if len(moves) >= 3: s = float(np.median(moves))
        dt = t - series[-1][0] if series else 1 / 60
        if dt > 0.05 and abs(s) > 0.5 * S:
            findings.append((t, "hitch", f"{dt * 1000:.0f} ms between frames while the thread moved {s / S:+.1f} pt"))
        series.append((t, s / S, dt))
        # Each bubble whole in view, carried by the thread's shift: where is it now?
        for lane, before, now in (("left", prevL, L), ("right", prevR, R)):
            for (a, b) in before:
                if a <= lo + 2 or b >= bottom - 2: continue
                pa, pb = a + s, b + s
                cand = [(x, y) for (x, y) in now if abs(x - pa) < 8 * S or abs(y - pb) < 8 * S]
                if not cand: continue
                x, y = min(cand, key=lambda r: min(abs(r[0] - pa), abs(r[1] - pb)))
                rt, rb = (x - pa) / S, (y - pb) / S
                if abs(rt) > 1 and abs(rb) > 1 and (rt > 0) == (rb > 0) and abs(rt - rb) < 1.5:
                    findings.append((t, "against", f"{lane} bubble at {a / S:.0f} pt moved {rt:+.1f} pt against the thread"))
    elif series:
        series.append((t, 0.0, t - series[-1][0]))
    else:
        series.append((t, 0.0, 1 / 60))
    prev, prevL, prevR = prof, L, R
ff.wait()

# Motions of the thread: frames that move, with gaps under 60 ms joined.
i = 0
while i < len(series):
    if abs(series[i][1]) <= 0.25: i += 1; continue
    j = i
    while True:
        k = j + 1
        while k < len(series) and abs(series[k][1]) <= 0.25 and series[k][0] - series[j][0] < 0.06: k += 1
        if k < len(series) and abs(series[k][1]) > 0.25 and series[k][0] - series[j][0] < 0.06: j = k
        else: break
    seg = [x for x in series[i:j + 1] if abs(x[1]) > 0.25]
    steps = [s for _, s, _ in seg]
    total = sum(steps)
    t0 = seg[0][0]
    big = [s for s in steps if abs(s) > 0.5]
    if any((a > 0) != (b > 0) for a, b in zip(big, big[1:])):
        findings.append((t0, "bob", "the thread turned back, steps " + " ".join(f"{s:+.1f}" for s in steps[:24])))
    if 0.5 <= abs(total) <= 4:
        findings.append((t0, "stray", f"the thread moved {total:+.1f} pt in all, over {len(steps)} frames"))
    tail = [abs(s) / max(dt, 1 / 240) / 60 for _, s, dt in seg[-6:]]   # pt per 60 Hz frame
    if len(steps) >= 8 and all(0.3 < s <= 2.5 for s in tail) and all(b > 0.92 * a for a, b in zip(tail, tail[1:])):
        findings.append((seg[-6][0], "drift", "the thread creeps without settling: " + " ".join(f"{s:+.1f}" for s in steps[-6:])))
    v = [s / max(dt, 1 / 240) for _, s, dt in seg]
    for k in range(1, len(seg) - 1):
        slow = seg[k][2] > 0.034 or seg[k - 1][2] > 0.034
        if not slow and abs(steps[k]) > 4 and abs(v[k]) > 3 * max(abs(v[k - 1]), abs(v[k + 1])):
            findings.append((seg[k][0], "jump", f"the thread jumped {steps[k]:+.1f} pt in one frame"))
    i = j + 1

# The composer's row: it moves only with the keyboard, hundreds of points one way. Its motions: runs of frames that move.
k = 1
while k < len(comp):
    if comp[k][1] is None or comp[k - 1][1] is None or abs(comp[k][1] - comp[k - 1][1]) <= 0.75: k += 1; continue
    j = k
    while j + 1 < len(comp) and comp[j + 1][1] is not None and (abs(comp[j + 1][1] - comp[j][1]) > 0.75 or comp[j + 1][0] - comp[j][0] < 0.05): j += 1
    steps = [comp[m][1] - comp[m - 1][1] for m in range(k, j + 1)]
    big = [x for x in steps if abs(x) > 0.75]
    turned = any((a > 0) != (b > 0) for a, b in zip(big, big[1:]))
    if abs(sum(steps)) < 100 or turned:
        findings.append((comp[k][0], "composer", f"the composer's row moved {sum(steps):+.1f} pt in all" + (", turning back" if turned else "")))
    k = j + 1

findings.sort()
counted = [x for x in findings if x[1] != "hitch"]
print(f"{video.split('/')[-1]}: from {up or 0:.2f}s, {len(series)} frames, the thread moving in "
      f"{sum(1 for x in series if abs(x[1]) > 0.25)}; {len(counted)} findings, {len(findings) - len(counted)} hitches")
for t, kind, what in findings[:60]:
    print(f"  {t:6.2f}s  {kind:8s} {what}")
if ROLL:
    # In colour, the window only: each frame's step line, found from the mark (its tangerine pixels in the bubble's lane).
    rp = subprocess.Popen(["ffmpeg", "-v", "fatal", "-ss", str(ROLL[0]), "-to", str(ROLL[1]), "-i", video, "-fps_mode", "passthrough",
                           "-vf", f"scale={W}:{H}", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], stdout=subprocess.PIPE)
    while True:
        b = rp.stdout.read(W * H * 3)
        if len(b) < W * H * 3: break
        c = np.frombuffer(b, np.uint8).reshape(H, W, 3).astype(np.int16)
        lane = c[:, 16 * S:60 * S]
        mark = (lane[..., 0] > 190) & (lane[..., 1] > 90) & (lane[..., 1] < 190) & (lane[..., 2] < 110)
        ys = np.nonzero(mark.any(axis=1))[0]
        if len(ys) < 4 * S: continue
        y = int(ys.min())
        roll.append(c[y - 2 * S:y + 20 * S, 60 * S:390 * S].mean(axis=2))
    if len(roll) > 2:
        a, z = roll[0], roll[-1]
        def d(x, y):   # the least difference with the two lined up to within 8 px (the mark's own motion moves the band)
            return min(float(np.abs(x[max(0, k):len(x) + min(0, k)] - y[max(0, -k):len(y) + min(0, -k)]).mean()) for k in range(-8, 9))
        edge = d(a, z)
        mid = [k for k, r in enumerate(roll) if d(r, a) > 0.25 * edge and d(r, z) > 0.25 * edge]
        print(f"  roll: {len(mid)} frames mid-roll of {len(roll)} (first-to-last difference {edge:.1f})")
    else:
        print("  roll: no thinking bubble found in the window")
if "--series" in args:
    for t, s, dt in series: print(f"{t:6.3f} {s:+6.2f} dt {dt * 1000:5.1f}")
