#!/usr/bin/env python3
"""rec.py <App.app> <outdir> [ids…]: record the scenes of scenes.json on one simulator of its own, one at a time.
Stops by itself when somebody uses the Mac (idle under 60 s) unless ANYWAY=1. Raw clips: <outdir>/<id>.mov, start in <id>.json"""
import json, os, re, signal, subprocess as sp, sys, time, glob
APP, OUT, only = sys.argv[1], sys.argv[2], sys.argv[3:]
ID, NAME = 'dev.otto.app', os.environ.get('SIM', 'Otto Review Shots')
AD = os.environ['AGENT_DEVICE'].split() if os.environ.get('AGENT_DEVICE') else ['/opt/homebrew/bin/node', sorted(glob.glob(os.path.expanduser('~/.t3/tools/agent-device/*/node_modules/agent-device/bin/agent-device.mjs')))[-1]]
os.environ['PATH'] = '/opt/homebrew/bin:' + os.environ['PATH']; os.makedirs(OUT, exist_ok=True)
def run(*a, timeout=240, **k):
    try: return sp.run(a, capture_output=True, text=True, timeout=timeout, **k)
    except sp.TimeoutExpired:
        print('   too slow:', ' '.join(map(str, a))[:120], flush=True)
        return sp.CompletedProcess(a, 124, '', 'too slow')
def idle():
    m = re.search(r'"HIDIdleTime" = (\d+)', run('ioreg', '-c', 'IOHIDSystem').stdout); return int(m[1]) / 1e9 if m else 0
def device():
    for l in run('xcrun', 'simctl', 'list', 'devices', 'available').stdout.splitlines():
        m = re.match(rf'\s+{re.escape(NAME)} \(([0-9A-F-]+)\) \((\w+)\)', l)
        if m: return m[1], m[2]
    rts = [r['identifier'] for r in json.loads(run('xcrun', 'simctl', 'list', '-j', 'runtimes').stdout)['runtimes'] if r['platform'] == 'iOS' and r['isAvailable']]
    types = {t['name']: t['identifier'] for t in json.loads(run('xcrun', 'simctl', 'list', '-j', 'devicetypes').stdout)['devicetypes']}
    for rt in sorted(rts, key=lambda r: ('27-0' not in r, '27-1' not in r, r)):
        for t in ('iPhone 18 Pro', 'iPhone 17 Pro', 'iPhone 16 Pro'):
            if t not in types: continue
            made = run('xcrun', 'simctl', 'create', NAME, types[t], rt); u = made.stdout.strip()
            print('simulator:', t, rt, u or made.stderr.strip()[:160], flush=True)
            if re.fullmatch(r'[0-9A-F-]{36}', u): return u, 'Shutdown'
    sys.exit('no simulator could be made')
DEV, state = device(); S = lambda *a, **k: run('xcrun', 'simctl', *a, **k)
if state != 'Booted': print(S('boot', DEV).stderr); S('bootstatus', DEV, '-b', timeout=900); print('started', flush=True); time.sleep(60 if os.environ.get('SLOW') else 0)
S('install', DEV, APP, timeout=200); S('ui', DEV, 'appearance', 'dark'); S('privacy', DEV, 'grant', 'microphone', ID)
S('status_bar', DEV, 'override', '--time', '9:41', '--batteryLevel', '100', '--batteryState', 'charged', '--cellularBars', '4', '--wifiBars', '3', '--dataNetwork', 'wifi')
S('launch', DEV, ID, '-onboarded', 'YES', '-noNotificationPrompt'); time.sleep(8); S('terminate', DEV, ID)
def ad(*a):
    r = run(*AD, *a, '--platform', 'ios', '--udid', DEV, '--session', 'review', timeout=90)
    if r.returncode: print('   ad', a, (r.stdout + r.stderr).strip()[:300])
    return r
def drawn(limit=60):
    """Seconds until the chat or a screen is up: a black screen, or the dots alone, make a tiny picture."""
    t = time.time(); time.sleep(2) # the home screen is still there for a moment
    while time.time() - t < limit:
        S('io', DEV, 'screenshot', '/tmp/look.png')
        if os.path.exists('/tmp/look.png') and os.path.getsize('/tmp/look.png') > 200_000: return time.time() - t
        time.sleep(.25)
    print('   never drew'); return limit
SLOW = bool(os.environ.get('SLOW'))
TAPS = any(st[0] != 'wait' for sc in json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'scenes.json'))) if not only or sc[1] in only for st in sc[6])
if SLOW and TAPS: # builds the tapping helper while nothing else runs
    r0 = run(*AD, 'prepare', 'ios-runner', '--platform', 'ios', '--udid', DEV, '--timeout', '600000', timeout=660); print('tool built:', r0.returncode, (r0.stdout + r0.stderr)[-400:], flush=True)
if SLOW:
    for i in range(3):
        S('launch', DEV, ID, '-wipeDefaults', '-onboarded', 'YES', '-noNotificationPrompt', '-demoThread'); took = drawn(120); print('warm-up', i, round(took, 1), 's', flush=True)
        if i == 2 and took >= 120: sys.exit('the app never drew')
        time.sleep(4); S('terminate', DEV, ID); time.sleep(1)
        if took < 12: break
    if TAPS:
        o = run(*AD, 'open', ID, '--platform', 'ios', '--udid', DEV, '--session', 'review', '--timeout', '400000', timeout=600); print('tool ready:', o.returncode, (o.stdout + o.stderr)[-300:], flush=True)
        p0 = run(*AD, 'press', '200', '400', '--platform', 'ios', '--udid', DEV, '--session', 'review', timeout=300); print('first press:', p0.returncode, (p0.stdout + p0.stderr)[:300], flush=True)
        if o.returncode or p0.returncode: S('shutdown', DEV); sys.exit('the tapping tool never worked')
TAP = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'taps.json')))
def act(s):
    k = s[0]
    if k == 'wait': time.sleep(s[1])
    elif k == 'tap': ad('press', *([TAP[s[1]]] if isinstance(TAP.get(s[1]), str) else [str(x) for x in TAP[s[1]]] if s[1] in TAP else [re.sub(r'=(.*)', r'="\1"', s[1])]))
    elif k == 'xy': ad('press', str(s[1]), str(s[2]))
    elif k == 'double': ad('press', str(s[1]), str(s[2]), '--count', '2', '--interval-ms', '80')
    elif k == 'long': ad('longpress', str(s[1]), str(s[2]), '700')
    elif k == 'swipe': ad('gesture', 'pan', str(s[1]), str(s[2]), str(s[3] - s[1]), str(s[4] - s[2]), str(s[5]))
    elif k == 'type': ad('type', s[1])
try:
    for group, cid, title, note, args, lead, steps in json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'scenes.json'))):
        if only and cid not in only: continue
        if not os.environ.get('ANYWAY') and idle() < 60: print('somebody is at the Mac, stopping before', cid); break
        S('terminate', DEV, ID); time.sleep(.4)
        data = S('get_app_container', DEV, ID, 'data').stdout.strip()
        if data: sp.run(f'rm -rf "{data}/Library/Application Support/"* "{data}/Library/Caches/"*', shell=True)
        S('spawn', DEV, 'defaults', 'delete', ID); S('spawn', DEV, 'defaults', 'write', ID, 'walkieHintAt', '-float', str(int(time.time())))
        base = ['-wipeDefaults', '-noNotificationPrompt']
        base += [] if '-onboarding' in args else ['-onboarded', 'YES']
        if args[0] == 'DEAD': args = ['-serverURL', 'http://127.0.0.1:9', '-serverToken', 'demo-token'] + args[1:]
        taps = any(s[0] != 'wait' for s in steps)
        if taps: ad('open', ID, '--relaunch', *[x for a in [*base, *args] for x in ('--launch-args', a)]); drawn() if SLOW else None; time.sleep(lead)
        f = f'{OUT}/{cid}.mov'
        if os.path.exists(f): os.remove(f)
        p = sp.Popen(['xcrun', 'simctl', 'io', DEV, 'recordVideo', '--codec=h264', '--force', f], stderr=sp.PIPE, text=True)
        said = []
        while True:
            l = p.stderr.readline(); said.append(l)
            if not l or 'Recording started' in l: break
        if not said[-1]: print('NO RECORDING', cid, ''.join(said), p.wait()); continue
        t0 = time.time()
        if taps: time.sleep(.8); start = 0
        else: S('launch', DEV, ID, *base, *args); drawn() if SLOW and '-onboarding' not in args else None; start = max(0, time.time() - t0 - .5); time.sleep(lead)
        for s in steps: act(s)
        n = time.time() - t0; p.send_signal(signal.SIGINT)
        try: p.wait(120)
        except sp.TimeoutExpired: p.kill(); print('the recording never closed:', cid, flush=True); continue
        json.dump({'start': round(start, 2), 'len': round(n, 2)}, open(f'{OUT}/{cid}.json', 'w')); print(cid, round(n, 1), 's', os.path.getsize(f) // 1024, 'KB', flush=True)
finally:
    S('terminate', DEV, ID); run(*AD, 'close', '--session', 'review')
    if not os.environ.get('KEEP'): S('shutdown', DEV)
