#!/usr/bin/env python3
"""rec.py <App.app> <outdir> [ids…]: record the scenes of scenes.json on one simulator of its own, one at a time.
Stops by itself when somebody uses the Mac (idle under 60 s) unless ANYWAY=1. Raw clips: <outdir>/<id>.mov, start in <id>.json"""
import json, os, re, signal, subprocess as sp, sys, time, glob
APP, OUT, only = sys.argv[1], sys.argv[2], sys.argv[3:]
ID, NAME = 'dev.otto.app', 'otto-review'
AD = os.environ['AGENT_DEVICE'].split() if os.environ.get('AGENT_DEVICE') else ['/opt/homebrew/bin/node', sorted(glob.glob(os.path.expanduser('~/.t3/tools/agent-device/*/node_modules/agent-device/bin/agent-device.mjs')))[-1]]
os.environ['PATH'] = '/opt/homebrew/bin:' + os.environ['PATH']; os.makedirs(OUT, exist_ok=True)
run = lambda *a, **k: sp.run(a, capture_output=True, text=True, timeout=k.pop('timeout', 60), **k)
def idle():
    m = re.search(r'"HIDIdleTime" = (\d+)', run('ioreg', '-c', 'IOHIDSystem').stdout); return int(m[1]) / 1e9 if m else 0
def device():
    for l in run('xcrun', 'simctl', 'list', 'devices', 'available').stdout.splitlines():
        m = re.match(rf'\s+{NAME} \(([0-9A-F-]+)\) \((\w+)\)', l)
        if m: return m[1], m[2]
    rt = [r for r in json.loads(run('xcrun', 'simctl', 'list', '-j', 'runtimes').stdout)['runtimes'] if r['platform'] == 'iOS' and r['isAvailable']][-1]['identifier']
    return run('xcrun', 'simctl', 'create', NAME, next(t['identifier'] for w in ('iPhone 18 Pro', 'iPhone 17 Pro') for t in json.loads(run('xcrun', 'simctl', 'list', '-j', 'devicetypes').stdout)['devicetypes'] if t['name'] == w), rt).stdout.strip(), 'Shutdown'
DEV, state = device(); S = lambda *a, **k: run('xcrun', 'simctl', *a, **k)
if state != 'Booted': print(S('boot', DEV).stderr); S('bootstatus', DEV, '-b', timeout=400)
S('install', DEV, APP, timeout=200); S('ui', DEV, 'appearance', 'dark'); S('privacy', DEV, 'grant', 'microphone', ID)
S('status_bar', DEV, 'override', '--time', '9:41', '--batteryLevel', '100', '--batteryState', 'charged', '--cellularBars', '4', '--wifiBars', '3', '--dataNetwork', 'wifi')
S('launch', DEV, ID, '-onboarded', 'YES', '-noNotificationPrompt'); time.sleep(8); S('terminate', DEV, ID)
def ad(*a):
    r = run(*AD, *a, '--platform', 'ios', '--udid', DEV, '--session', 'review', timeout=45)
    if r.returncode: print('   ad', a, (r.stdout + r.stderr).strip()[:300])
    return r
TAP = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'taps.json')))
def act(s):
    k = s[0]
    if k == 'wait': time.sleep(s[1])
    elif k == 'tap': ad('press', *([TAP[s[1]]] if isinstance(TAP.get(s[1]), str) else [str(x) for x in TAP[s[1]]] if s[1] in TAP else [re.sub(r'=(.*)', r'="\1"', s[1])]))
    elif k == 'xy': ad('press', str(s[1]), str(s[2]))
    elif k == 'double': ad('press', str(s[1]), str(s[2]), '--double-tap')
    elif k == 'long': ad('longpress', str(s[1]), str(s[2]), '700')
    elif k == 'swipe': ad('swipe', *map(str, s[1:5]), str(s[5]))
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
        if taps: S('launch', DEV, ID, *base, *args); time.sleep(lead); ad('open', ID, '--foreground') if os.environ.get('AD_OPEN') else None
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
        else: S('launch', DEV, ID, *base, *args); start = time.time() - t0 + lead; time.sleep(lead)
        for s in steps: act(s)
        n = time.time() - t0; p.send_signal(signal.SIGINT); p.wait(30)
        json.dump({'start': round(start, 2), 'len': round(n, 2)}, open(f'{OUT}/{cid}.json', 'w')); print(cid, round(n, 1), 's', os.path.getsize(f) // 1024, 'KB', flush=True)
finally:
    S('terminate', DEV, ID); run(*AD, 'close', '--session', 'review')
    if not os.environ.get('KEEP'): S('shutdown', DEV)
