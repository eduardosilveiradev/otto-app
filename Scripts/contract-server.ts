/**
 * A stand-in for otto/server.ts that speaks the app's wire plus the additions of
 * design/hillclimb-2026-11-16/server-contract.md, so the app's side of them can be checked on a
 * simulator before the server has them. Delete it once otto-core does: its apptwin.ts then covers this.
 *
 *   bun Scripts/contract-server.ts <port> [connect-delay-ms] [old|noscreen|noimage]
 *
 * `old` answers as today's server does (none of the contract). `connect-delay-ms` holds the socket back,
 * for timing a launch through a slow tunnel. Launch the app at it with
 * `-onboarded YES -serverURL http://127.0.0.1:<port> -serverToken t`. Every request and frame is logged.
 *
 *   curl -X POST 'localhost:<port>/test/raise?kind=cal'      raise an approval that offers scopes (kind=draft: an email)
 *   curl -X POST 'localhost:<port>/test/revoke?token=t'      revoke a token as `apptokens.ts revoke` does: its sockets close with 4401,
 *                                                            and it gets a 401 from then on (token `revoked` always does)
 *   curl -X POST 'localhost:<port>/test/settle?id=a-cal'     settle it as the Mac would
 *   add &quiet=1 to either to send no socket frame, so only GET /app/approvals can tell the phone
 *   curl -X POST 'localhost:<port>/test/browser'             show a page Otto is stuck on, that it will hand over
 *   curl -X POST 'localhost:<port>/test/working'             Otto starts a turn ("Reading your mail"): the header that Stop is on
 *   curl -X POST 'localhost:<port>/test/turn?todos=9&bubbles=1'  a whole turn as otto-core sends it (PR #298): steps with their
 *                                                            `short`, the list ticked through, then the `composing` span
 *                                                            around the reply's bubbles (&compose= or COMPOSE_MS ms before
 *                                                            each, 900; 0 for a span of a few ms). `old` sends no `short` and no `composing`.
 *                                                            TURN_ON_SEND=<todos> plays one for every message you send.
 *   curl -X POST 'localhost:<port>/test/quoted?drop=1'       a three-bubble reply quoting a message of yours, as otto-core sends one;
 *                                                            drop=1 closes the socket after the first bubble, so the app catches
 *                                                            the other two up from history while they still pace out.
 *
 * Talk (otto-core's otto/talk.ts), unless `old`: talk.start is answered, the turn's audio is taken and dropped, and
 * talk.end gets a transcript, then an answer whose voice is the WAV clips in TALK_CLIPS (a folder of s<sentence>-<n>.wav,
 * cut as the Mac cuts them), sent TALK_PACE times slower than they play (1.3: a busy Mac), each late or early by up
 * to TALK_JITTER of its length, with a talk.timing frame and a pause before each sentence as the Mac's speech makes.
 * The answer also comes as a thread message, as otto-core sends it. TALK_DROP=speaking|ended|final|answer closes the
 * socket at that stage and stays unreachable for TALK_DOWN seconds (7): a lift, a tunnel, cellular. A closed socket's
 * turns go as otto-core's do: one still being said or written down is dropped, one already written down gets its answer
 * as a thread message only. POST /app/voice takes a note in once per id. Every turn Otto takes in is logged as
 * "TURN <n>", and one refused as already in as "deduped": one utterance should make exactly one TURN.
 * talk.screen is logged by size, never the picture. `noscreen` answers it as otto-core's talk.ts did before it knew
 * the frame, talk.error "unknown talk frame"; `noimage` takes `off` and refuses only a picture, so the refusal
 * lands in the middle of a turn.
 *
 * A voice note's live words (words.*, the hello's "words"), unless `old`: a canned sentence in two languages, a word for
 * every 0.35 s of sound, sent whole each time it grows. WORDS_CMD='<command>' hears the sound instead: it gets the app's
 * words.* frames as lines on its stdin and prints words.partial frames as lines. WORDS=0 leaves the hello without it;
 * WORDS=fail gives up (words.error) after two seconds of sound. NOTE_TEXT='<words>' is what a note is transcribed as.
 *
 * GET /app/dash/people lists made-up people, for iPhone Search.
 *
 * What's new as otto-core's docs/app-api.md has it, unless `old` (404, as an Otto from before the log): GET
 * /app/dash/changelog answers the doc's sample, and the what's-new message is the doc's frame. Its button is the app's
 * own: a tap on it must never reach this log.
 *   curl -X POST 'localhost:<port>/test/whatsnew'              the what's-new message, to whoever is connected and to history
 *
 * Pins as otto-core's pins.ts keeps them: GET /app/pins, POST /app/pins and /app/pins/unpin {id} (404 for an id history
 * hasn't got), and the whole list as a "pins" frame to every app on each change and on every connect. Your messages go
 * into history, so they can be pinned too.
 *   curl -X POST 'localhost:<port>/test/pin?id=h2'            pin (or /test/unpin) as the Mac would, from another device
 *   curl -X POST 'localhost:<port>/test/showoff?seconds=20'    show-off mode for 20 s: pins go empty, and come back with no frame
 *
 * "Ring my phone" as otto-core's deskquiet.ts keeps it, unless `old`: a ring.phone frame on every connect and every change,
 * {"type":"ring.phone","on"} from any app sets it and comes back to all of them, and an off while off sends nothing.
 *   curl -X POST 'localhost:<port>/test/ring?on=0'             the Mac turns it off (input there); on=1 turns it on
 *
 * Recorded cards and loops as otto-core has them: GET /app/dash/loops, the brief's, POST /app/loop {id, done}; a tap on a card's action
 * closes that card alone (`done` on it in /app/history) and goes to the other devices as "button_tapped" with `card`.
 *   curl -X POST 'localhost:<port>/test/recorded'             a reply carrying a loop (a long one), a memory and a button
 *   curl -X POST 'localhost:<port>/test/used?card=l1'         that card used on another device (&quiet=1: only history says so)
 *   curl -X POST 'localhost:<port>/test/loops?down=1'         POST /app/loop answers 503 until down=0; stale=1 keeps serving
 *                                                            the brief as it is now, as otto-core does until it has rebuilt it
 */
const port = Number(process.argv[2] ?? 4599), delay = Number(process.argv[3] ?? 0), old = process.argv[4] === 'old', noscreen = process.argv[4] === 'noscreen', noimage = process.argv[4] === 'noimage'
const log = (...a: unknown[]) => console.log(new Date().toISOString().slice(11, 23), ...a)
const sockets = new Set<any>()
import { readdirSync, readFileSync } from 'fs'
const clipDir = process.env.TALK_CLIPS, pace = Number(process.env.TALK_PACE ?? 1), jitter = Number(process.env.TALK_JITTER ?? 0)
const clips = clipDir ? readdirSync(clipDir).filter(f => /^s\d+-\d+\.wav$/.test(f)).sort() : []
const cuts = new Set<string>()
type Talk = { turn: string; phase: 'mic' | 'written' | 'answering'; audio: number }
const talks = new Map<unknown, Talk>()
const hearsWords = !old && process.env.WORDS !== '0'
const canned = 'Allora Otto, I just talked to Marco e mi ha detto che la riunione è spostata a domani mattina, so can you please move everything else to the afternoon?'.split(' ')
const notes = new Map<unknown, { id: string; bytes: number; said: number }>()
/** Hears the sound for real, for whichever socket is recording. */
const hearing = hearsWords && process.env.WORDS_CMD ? Bun.spawn(['sh', '-c', process.env.WORDS_CMD], { stdin: 'pipe', stdout: 'pipe', stderr: 'inherit' }) : undefined
if (hearing) void (async () => {
  let rest = ''
  for await (const c of hearing.stdout.pipeThrough(new TextDecoderStream())) {
    const lines = (rest + c).split('\n'); rest = lines.pop()!
    for (const l of lines) for (const [ws, n] of notes) if (l.includes(n.id)) (ws as { send(s: string): void }).send(l)
  }
})()
function words(ws: { send(s: string): void }, f: { type: string; id: string; audio?: string }): void {
  if (f.type === 'words.start') { notes.set(ws, { id: f.id, bytes: 0, said: 0 }); log('words.start', f.id) }
  const n = notes.get(ws)
  if (hearing) { hearing.stdin.write(JSON.stringify(f) + '\n'); hearing.stdin.flush() }
  if (!n || n.id !== f.id) { log(f.type, 'for a note that is over'); return }
  if (f.type === 'words.audio') {
    n.bytes += Buffer.from(f.audio ?? '', 'base64').length
    const said = Math.min(canned.length, Math.floor(n.bytes / 32000 / 0.35))
    if (process.env.WORDS === 'fail' && n.bytes > 64000) { notes.delete(ws); ws.send(JSON.stringify({ type: 'words.error', id: n.id, error: 'live words stopped' })); log('words.error', n.id); return }
    if (!hearing && said > n.said) { n.said = said; ws.send(JSON.stringify({ type: 'words.partial', id: n.id, text: canned.slice(0, said).join(' ') })) }
  }
  if (f.type === 'words.end') { notes.delete(ws); log('words.end', f.id, `${(n.bytes / 32000).toFixed(1)} s of sound`) }
}
/** What a note or a talk's turn is heard as. */
const noteText = process.env.NOTE_TEXT ?? 'Why is the sky blue?'
const answerText = process.env.TALK_TEXT ?? 'Sunlight is a mix of every colour. The air scatters blue light much more than red.'
const dropAt = process.env.TALK_DROP, downFor = Number(process.env.TALK_DOWN ?? 7) * 1000
let downUntil = 0, dropped = false
const changelog = {   // docs/app-api.md's example, as written
  channel: 'nightly', currentVersion: '0.17', currentName: '2026-12-06:0.17',
  releases: [{ name: '2026-12-06:0.17', version: '0.17', date: '2026-12-06', entries: [
    { kind: 'new', text: 'Coding jobs appear on their project boards.', app: 'Mac', highlight: true },
    { kind: 'fixed', text: 'Reminders keep their schedule through edits.', app: null, highlight: false }] }],
  unreleased: { name: null, version: null, date: null, entries: [
    { kind: 'fixed', text: 'Voice replies finish in Talk and Siri.', app: 'iPhone', highlight: false }] },
}
const rows: Record<string, unknown>[] = [   // the thread since start, as /app/history serves it
  { dir: 'out', text: 'Morning. Two things today: the dentist at 16:00 and the boiler man between 9 and 11.', ts: new Date(Date.now() - 3600_000).toISOString(), id: 'h1' },
  { dir: 'out', text: '', ts: new Date(Date.now() - 3500_000).toISOString(), id: 'h2', card: { title: 'This week', blocks: [{ type: 'progress', value: 0.6, label: '3 of 5 workouts' }], actions: [{ label: 'Log a workout', data: 'log a workout' }] } },
]
type Recorded = { kind: string; id: string; title: string; detail?: string; action?: { label: string; data: string }; done?: string }
type LoopRow = { id: string; text: string; tags: string[]; createdAt: string; due?: string; status: string; closedReason?: string; closedAt?: string }
const longLoop = 'Ask the landlord about the boiler: it drops out every time the shower and the kitchen tap run together, the pressure gauge sits under 1 bar by the evening, and the engineer who came in October said the expansion vessel needs replacing but never sent the quote. '
  + 'Get the quote in writing, check whether the contract makes it the landlord\u2019s bill, and settle a day for the work before the cold week. Mention the damp patch under the bathroom window as well, with the photos from last Sunday, and ask who pays for the second visit if the part has to be ordered. '
  + 'If there is no answer by Friday, call the agency instead and ask for Teresa, who handled the last repair.'
const loops: LoopRow[] = [
  { id: 'l1', text: longLoop, tags: ['home'], createdAt: new Date(Date.now() - 86400_000).toISOString(), status: 'open' },
  { id: 'l2', text: 'Pay electric bill, \u20ac112', tags: ['money'], createdAt: new Date(Date.now() - 5 * 86400_000).toISOString(), due: new Date(Date.now() - 86400_000).toISOString().slice(0, 10), status: 'open' },
  { id: 'l3', text: 'Renew gym membership', tags: [], createdAt: new Date(Date.now() - 9 * 86400_000).toISOString(), status: 'done', closedReason: 'Paid on the 2nd', closedAt: new Date(Date.now() - 2 * 86400_000).toISOString() },
]
let loopsDown = false, staleBrief: ReturnType<typeof brief> | undefined
const brief = () => ({ asOf: new Date().toISOString(), events: [], inbox: [], bulk: 0, loops: loops.filter(l => l.status === 'open').map(l => ({ id: l.id, title: l.text, due: l.due })), triggers: [] })
function setLoop(id: string, done: boolean) {
  const l = loops.find(l => l.id === id); if (!l) return false
  l.status = done ? 'done' : 'open'; l.closedAt = done ? new Date().toISOString() : undefined; l.closedReason = undefined
  log('loop', id, l.status); return true
}
/** As otto-core's appSyncedTap: one card's action, once; the tap's own device isn't told. */
function useCard(data: string, op: string, from?: unknown, quiet = false) {
  for (const row of rows) for (const c of (row.recorded ?? []) as Recorded[]) {
    if (c.action?.data !== data || c.done) continue
    c.done = c.action.label
    if (c.kind === 'loop') setLoop(c.id, true)
    const ts = new Date().toISOString()
    rows.push({ dir: 'in', kind: 'tap', text: c.done, ts, id: op })
    if (!quiet) for (const s of sockets) if (s !== from) s.send(JSON.stringify({ type: 'button_tapped', id: row.id, op, data, label: c.done, ts, card: c.id }))
    log('card used', c.id, c.done); return
  }
}
// Further back than /app/history goes: only a search finds these.
const ancient = [
  { dir: 'in', text: 'Who was the C++ tutor Marta liked?', ts: '2026-03-02T09:00:00.000Z', id: '5F0B3C1E-8C56-4A52-9B7B-0F4E1C2D3A4B' },
  { dir: 'out', text: 'Paolo, the C++ tutor near the Duomo. Marta had six lessons with him.', ts: '2026-03-02T09:00:20.000Z', id: 'a1' },
]
let ringUntil = 0
const ringFrame = () => JSON.stringify(Date.now() < ringUntil ? { type: 'ring.phone', on: true, until: new Date(ringUntil).toISOString() } : { type: 'ring.phone', on: false })
function setRing(on: boolean, why: string) {
  if (!on && Date.now() >= ringUntil) return   // off already: nothing to say
  ringUntil = on ? Date.now() + 12 * 3600_000 : 0
  log(`ring my phone ${on ? 'on' : 'off'}: ${why}`)
  for (const ws of sockets) ws.send(ringFrame())
}
type Pin = { id: string; pinnedAt: string; message: Record<string, unknown> }
let pins: Pin[] = [], showoffUntil = 0
const visiblePins = () => Date.now() < showoffUntil ? [] : pins
const pinsFrame = () => JSON.stringify({ type: 'pins', pins: visiblePins() })
/** POST /app/pins and /app/pins/unpin, as otto/http.ts's appPin: the list, or the status it refuses with. */
function setPin(id: unknown, on: boolean): Pin[] | number {
  if (typeof id !== 'string' || !id) return 400
  const row = rows.findLast(r => r.id === id)
  if (on && !row) return 404
  const at = pins.findIndex(p => p.id === id)
  if (on) pins = at >= 0 ? pins.map(p => p.id === id ? { ...p, message: row! } : p) : [...pins, { id, pinnedAt: new Date().toISOString(), message: row! }].slice(-20)
  else pins = pins.filter(p => p.id !== id)
  log(on ? 'pin' : 'unpin', id, '->', pins.length)
  for (const ws of sockets) ws.send(pinsFrame())
  return visiblePins()
}
const taken = new Map<string, string>()   // what Otto took in, by id: one per thing you said
function takeIn(id: string, how: string): boolean {
  if (taken.has(id)) { log(`deduped ${how} ${id} (already in by ${taken.get(id)})`); return false }
  taken.set(id, how); log(`TURN ${taken.size} by ${how} ${id}`)
  rows.push({ dir: 'in', text: noteText, ts: new Date().toISOString(), id })
  return true
}
/** Otto's answer as a thread message, to whoever is connected and to history. */
const turnSteps: [string, string][] = [['Reading ShareViewController.swift', 'Reading ShareViewController'], ['Searching for "pendingShare"', 'Searching the code'],
  ['Editing ShareInbox.swift', 'Editing ShareInbox'], ['Writing ShareInboxTests.swift', 'Writing the tests'], ['Running the full test suite', 'Running the tests'],
  ['Building Otto for iPhone', 'Building for iPhone'], ['Opening a pull request', 'Opening a pull request']]
const turnTodos = ['Read the share-sheet code', 'Find where shares get dropped', 'Echo shares to the open app', 'Keep the share as a draft when the app is closed',
  'Add a test for a share with two photos', 'Run the full test suite', 'Build for the phone', 'Try it with a real share', 'Open the pull request']
async function turn(todos: number, bubbles: number, compose = Number(process.env.COMPOSE_MS ?? 900)) {
  const all = (f: object) => { log('send', JSON.stringify(f).slice(0, 120)); for (const ws of sockets) ws.send(JSON.stringify(f)) }
  const wait = (ms: number) => new Promise(r => setTimeout(r, ms))
  const step = (i: number) => { const [text, short] = turnSteps[i % turnSteps.length]; all(old ? { type: 'status', text } : { type: 'status', text, short }) }
  const items = Array.from({ length: todos }, (_, i) => turnTodos[i % turnTodos.length] + (i >= turnTodos.length ? ` (${i + 1})` : ''))
  const list = (at: number) => items.map((text, j) => ({ text, status: j < at ? 'completed' : j === at ? 'in_progress' : 'pending' }))
  all({ type: 'typing', on: true }); step(0); await wait(1500)
  for (let i = 0; i < todos; i++) { all({ type: 'todos', items: list(i) }); await wait(500); step(i + 1); await wait(900) }
  if (todos) { all({ type: 'todos', items: list(todos) }); await wait(700) }
  if (!old) all({ type: 'composing', on: true })
  await wait(compose)
  for (let b = 0; b < bubbles; b++) {
    const m = { type: 'message', id: crypto.randomUUID().slice(0, 8), text: b ? 'and the tests pass.' : 'done: shares now reach the open app.', ts: new Date().toISOString() }
    rows.push({ dir: 'out', ...m }); all(m)
    if (b + 1 < bubbles) await wait(compose)
  }
  if (!old) all({ type: 'composing', on: false })
  all({ type: 'typing', on: false }); all({ type: 'todos', items: [] })
}

/** As otto-core's toolcalls.ts: every bubble in history under one time before the first goes out, the quote on the
 *  first and the buttons on the last, then paced out, each stamped as it goes. */
async function quoted(drop: boolean) {
  const wait = (ms: number) => new Promise(r => setTimeout(r, ms))
  // Yours first, as an echo (sent from another device), so the quote has its message.
  const ask = { dir: 'in', text: 'Can the boiler man come on Thursday instead?', ts: new Date().toISOString(), id: crypto.randomUUID() }
  rows.push(ask); for (const ws of sockets) ws.send(JSON.stringify({ type: 'echo', id: ask.id, text: ask.text, ts: ask.ts }))
  await wait(2000)
  const ts = new Date().toISOString(), id = crypto.randomUUID().slice(0, 6)
  const texts = ['Yes, Thursday works for him.', 'He can come between 9 and 11, same as before.', 'Shall I tell him?']
  const bubbles = texts.map((text, i) => ({ type: 'message', id: `${id}-${i + 1}`, text, voice: null, ...(i === 0 ? { reply_to: ask.id } : {}),
    ...(i === texts.length - 1 ? { buttons: [{ label: 'Tell him', data: 'tell him' }] } : {}) }))
  rows.push(...bubbles.map(({ type, ...m }) => ({ dir: 'out', ts, ...m })))
  for (const [i, m] of bubbles.entries()) {
    // The first goes out a moment after history's time (the Mac does a little in between), so it's stamped later.
    if (i) { for (const ws of sockets) ws.send(JSON.stringify({ type: 'typing', on: true })); await wait(1800) } else await wait(50)
    log('send bubble', m.id); for (const ws of sockets) ws.send(JSON.stringify({ ...m, ts: new Date().toISOString() }))
    if (i === 0 && drop) for (const ws of sockets) ws.close(1001, 'drop')
  }
  for (const ws of sockets) ws.send(JSON.stringify({ type: 'typing', on: false }))
}

function answer(to: string) {
  const m = { type: 'message', id: crypto.randomUUID().slice(0, 8), text: answerText, ts: new Date().toISOString(), voice: null, reply_to: to }
  log('answer as a message to', to)
  rows.push({ dir: 'out', ...m }); for (const ws of sockets) ws.send(JSON.stringify(m))
}
function drop(ws: any, stage: string): boolean {
  if (dropped || dropAt !== stage) return false
  dropped = true; downUntil = Date.now() + downFor; log(`DROP at ${stage}, down ${downFor} ms`)
  ws.close(1001, 'lost'); return true
}
/** One answer's voice down the socket, clip by clip, at the Mac's pace. A WAV's length: its data bytes at 16-bit mono. */
async function speak(ws: any, turn: string) {
  let seq = 0, sentence = ''
  for (const f of clips) {
    if (seq === 4 && drop(ws, 'answer')) return
    if (cuts.has(turn)) return
    const wav = readFileSync(`${clipDir}/${f}`), seconds = (wav.length - 44) / 2 / wav.readUInt32LE(24)
    if (f.split('-')[0] !== sentence) {
      sentence = f.split('-')[0]
      await Bun.sleep(800)   // the next sentence's first clip, from the warm daemon
      ws.send(JSON.stringify({ type: 'talk.timing', turn, sentenceToAudioMs: 800 }))
    }
    await Bun.sleep(seconds * 1000 * (pace + (Math.random() * 2 - 1) * jitter))
    if (cuts.has(turn)) return
    log('clip', f, `${Math.round(seconds * 1000)} ms`)
    ws.send(JSON.stringify({ type: 'talk.audio', turn, seq: seq++, audio: wav.toString('base64'), format: 'wav' }))
  }
  ws.send(JSON.stringify({ type: 'talk.done', turn }))
}
const revoked = new Set(['revoked'])
const expires = () => new Date(Date.now() + 24 * 60_000).toISOString()
type Approval = Record<string, unknown> & { id: string }
const approvals = new Map<string, Approval>()
const alerted = new Set<string>()
const rules = new Map<string, Record<string, unknown>>([
  ['apply:diet', { id: 'apply:diet', label: 'memory clean-ups', created: '2026-11-03T09:12:00Z', uses: 4, lastUsed: '2026-11-14T03:00:00Z' }],
])
const memory = [
  { id: 'm1', store: 'durable', kind: 'preference', scope: 'me', name: 'coffee-order', description: 'Flat white, oat milk. No sugar.', updated: '2026-11-01T08:00:00Z', hits: 14, lastHitDays: 1 },
  { id: 'm2', store: 'durable', kind: 'fact', scope: 'me', name: 'office-wifi', description: 'Network: Studio-5G. Password in 1Password.', updated: '2026-09-02T12:00:00Z', hits: 0, badge: 'never' },
]
const person = (name: string, relationship: string | null, org: string | null, city: string | null, mentions: number[] = []) =>
  ({ name, relationship, city, timezone: null, org, notes: [{ at: '2026-11-02T09:00:00Z', text: 'Wants the deposit back by December.' }], inbound: 4, outbound: 2, lastContact: '2026-11-20T18:00:00Z', mentions })
const people = [person('Odalys Fenwright', 'landlord’s contact', 'Casa Lettings', 'Lisbon', [1]), person('Bruno Kestelmann', 'climbing partner', null, 'Porto'), person('Wren', null, null, null)]
const frame = (a: Approval) => JSON.stringify({ type: 'approval', ...a })
// The page Otto has open, for item 8: a grey picture, held or not.
const PAGE = 'data:image/jpeg;base64,/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAP//////////////////////////////////////////////////////////////////////////////////////wgALCAABAAEBAREA/8QAFBABAAAAAAAAAAAAAAAAAAAAAP/aAAgBAQABPxA='
let held = false, browsing = false
const browserFrame = () => JSON.stringify({ type: 'browser', image: PAGE, caption: 'accounts.example.com · stuck at the sign-in check', url: 'https://accounts.example.com/', ts: Date.now(), control: true, held })
const demo = (kind: string): Approval => kind === 'draft'
  ? { id: 'a-draft', title: 'Send email', summary: 'You asked me to tell the parents once the hall was booked.', files: [], expires: expires(),
      notes: old ? undefined : ['parents-3b@scuola.example is a list: everyone on it gets this.'],
      draft: old ? undefined : { channel: 'email', to: ['Marta Bianchi <marta@example.com>', 'parents-3b@scuola.example'], subject: 'Hall booked', body: 'Hi all,\n\nThe hall is booked.\n\nSam', attachments: ['Hall booking.pdf'] } }
  : { id: 'a-cal', title: 'Add 3 events to your calendar', summary: 'Adds the three parent meetings to your Home calendar.', files: [], expires: expires(),
      ...(old ? {} : { scopes: ['task', 'always'], rule: 'adding events to your calendar' }) }

Bun.serve({
  port, hostname: '127.0.0.1',
  async fetch(req, server) {
    const u = new URL(req.url), p = u.pathname
    if (p !== '/app') log(req.method, p + u.search, req.headers.get('x-otto-background') ? '(background)' : '')
    if (Date.now() < downUntil && !p.startsWith('/test/')) return new Response('down', { status: 503 })   // out of reach
    // A revoked device: every /app request, the socket's handshake too, gets otto/server.ts's bare 401.
    const token = req.headers.get('authorization')?.replace(/^Bearer /, '') ?? ''
    if (p.startsWith('/app') && revoked.has(token)) { log('401', p); return new Response(null, { status: 401 }) }
    if (p === '/test/revoke') {
      const t = u.searchParams.get('token') ?? ''; revoked.add(t)
      for (const ws of sockets) if (ws.data?.token === t) ws.close(4401, 'token revoked')
      return Response.json({ revoked: t })
    }
    if (p === '/app/voice' && req.method === 'POST' && !old) {
      const id = u.searchParams.get('id') ?? crypto.randomUUID()
      await req.arrayBuffer()
      log('note', id, 'via', u.searchParams.get('via') ?? '-')
      if (takeIn(id, 'note')) setTimeout(() => answer(id), 1500)
      return Response.json({ text: noteText })
    }
    if (p === '/app') { await Bun.sleep(delay); return server.upgrade(req, { data: { token } }) ? undefined : new Response('upgrade failed', { status: 400 }) }
    if (p === '/test/raise') {
      const a = demo(u.searchParams.get('kind') ?? 'cal'); approvals.set(a.id, a); alerted.delete(a.id)
      if (u.searchParams.get('quiet') !== '1') for (const ws of sockets) ws.send(frame(a))
      // Item 7: the push waits 5 s for a phone to say it alerted.
      if (!old) setTimeout(() => log(alerted.has(a.id) ? `no push for ${a.id}: the app alerted` : `PUSH for ${a.id}: no app said it alerted`), 5000)
      return Response.json(a)
    }
    if (p === '/test/settle') { const id = u.searchParams.get('id')!; approvals.delete(id); if (u.searchParams.get('quiet') !== '1') for (const ws of sockets) ws.send(JSON.stringify({ type: 'approval_done', id })); return Response.json({ ok: true }) }
    if (p === '/app/history') return Response.json(rows)
    if (p === '/app/history/search' && !old) {
      const q = (u.searchParams.get('q') ?? '').toLowerCase()
      const matches = [...ancient, ...rows].filter(r => q && String(r.text).toLowerCase().includes(q)).reverse().slice(0, 20)
      log('search', JSON.stringify(q), '->', matches.length)
      return Response.json({ matches })
    }
    if (p === '/app/pins' && req.method === 'GET') return Response.json({ pins: visiblePins() })
    if ((p === '/app/pins' || p === '/app/pins/unpin') && req.method === 'POST') {
      const r = setPin(((await req.json().catch(() => ({}))) as { id?: unknown }).id, p === '/app/pins')
      return typeof r === 'number' ? new Response(null, { status: r }) : Response.json({ pins: r })
    }
    if (p === '/test/pin' || p === '/test/unpin') { const r = setPin(u.searchParams.get('id'), p === '/test/pin'); return Response.json({ pins: r }) }
    if (p === '/test/showoff') {
      showoffUntil = Date.now() + Number(u.searchParams.get('seconds') ?? 20) * 1000
      for (const ws of sockets) { ws.send(JSON.stringify({ type: 'showoff', on: true, until: new Date(showoffUntil).toISOString() })); ws.send(pinsFrame()) }
      return Response.json({ until: new Date(showoffUntil).toISOString() })
    }
    if (p === '/app/brief') return Response.json(staleBrief ?? brief())
    if (p === '/app/settings') return Response.json({ toggles: [] })
    if (p === '/test/quoted') { void quoted(u.searchParams.get('drop') === '1'); return Response.json({ ok: true }) }
    if (p === '/test/turn') { void turn(Number(u.searchParams.get('todos') ?? 9), Number(u.searchParams.get('bubbles') ?? 1), Number(u.searchParams.get('compose') ?? process.env.COMPOSE_MS ?? 900)); return Response.json({ ok: true }) }
    if (old) return new Response('not found', { status: 404 })
    if (p === '/app/approvals') return Response.json([...approvals.values()])
    if (p === '/test/ring' && !old) { setRing(u.searchParams.get('on') === '1', 'from /test/ring'); return Response.json({ on: Date.now() < ringUntil }) }
    if (p === '/test/working') { for (const ws of sockets) { ws.send(JSON.stringify({ type: 'typing', on: true })); ws.send(JSON.stringify({ type: 'status', text: 'Reading your mail' })) }; return Response.json({ ok: true }) }
    if (p === '/test/browser') { browsing = true; held = false; for (const ws of sockets) ws.send(browserFrame()); return Response.json({ ok: true }) }
    if (p === '/app/browser/hold') { held = (await req.json() as { hold: boolean }).hold === true; for (const ws of sockets) ws.send(browserFrame()); return Response.json({ held }) }
    if (p === '/app/browser/input') {
        if (!held) return new Response('not held', { status: 409 })
        const input = await req.json() as Record<string, unknown>
        log('input', 'text' in input ? '{"text": <not logged>}' : JSON.stringify(input))   // what's typed is never written down
        for (const ws of sockets) ws.send(browserFrame())
        return Response.json({ ok: true })
    }
    if (p === '/app/dash/rules') return Response.json({ rules: [...rules.values()] })
    if (p.startsWith('/app/dash/rules/') && req.method === 'DELETE') return Response.json({ revoked: rules.delete(decodeURIComponent(p.slice('/app/dash/rules/'.length))) })
    if (p === '/app/dash/loops') return Response.json({ open: loops.filter(l => l.status === 'open'), plan: { close: [], propose: [], avoidance: [] }, recent: loops.filter(l => l.status !== 'open') })
    if (p === '/app/loop') { if (loopsDown) return new Response(null, { status: 503 }); const b = await req.json() as { id: string; done: boolean }; return setLoop(b.id, b.done) ? Response.json(b) : new Response(null, { status: 404 }) }
    if (p === '/test/loops') { loopsDown = u.searchParams.get('down') === '1'; staleBrief = u.searchParams.get('stale') === '1' ? brief() : undefined; return Response.json({ loopsDown, stale: !!staleBrief }) }
    if (p === '/test/recorded') {
      const recorded: Recorded[] = [{ kind: 'loop', id: 'l1', title: longLoop, detail: 'Open', action: { label: 'Done', data: 'close loop l1' } },
        { kind: 'memory', id: 'n1', title: 'The boiler engineer is called Paolo', detail: 'Remembered', action: { label: 'Forget it', data: 'forget note n1' } }]
      const m = { id: crypto.randomUUID().slice(0, 8), ts: new Date().toISOString(), text: 'noted both. shall i draft the message to the landlord?', buttons: [{ label: 'Draft it', data: 'draft it' }], recorded }
      rows.push({ dir: 'out', ...m }); for (const ws of sockets) ws.send(JSON.stringify({ type: 'message', ...m }))
      return Response.json({ id: m.id })
    }
    if (p === '/test/used') {
      const card = u.searchParams.get('card'), c = rows.flatMap(r => (r.recorded ?? []) as Recorded[]).find(c => c.id === card)
      if (c?.action) useCard(c.action.data, crypto.randomUUID(), undefined, u.searchParams.get('quiet') === '1')
      return Response.json({ card: c ?? null })
    }
    if (p === '/app/dash/people') return Response.json({ cards: people })
    if (p === '/app/dash/changelog') return Response.json(changelog)
    if (p === '/test/whatsnew') {
      const m = { type: 'message', id: crypto.randomUUID().slice(0, 8), ts: new Date().toISOString(), text: '2026-12-06:0.17 is live.', buttons: [], card: {
        title: 'what\u2019s new in 2026-12-06:0.17',
        blocks: [{ type: 'list', items: [{ title: 'new on Mac', detail: 'Coding jobs appear on their project boards.' }] }, { type: 'text', text: '1 fix' }],
        actions: [{ label: 'full changelog', data: 'open changelog' }] } }
      rows.push({ dir: 'out', ...m }); for (const ws of sockets) ws.send(JSON.stringify(m))
      return Response.json({ ok: true })
    }
    if (p === '/app/dash/memory') return Response.json({ items: memory, canForget: true, summary: { text: 'You work in design.', note: 'Rewritten nightly.' }, generatedAt: new Date().toISOString(), graph: { c: [], clusters: [] } })
    if (p === '/app/dash/memory/item') return Response.json({ body: 'Flat white, oat milk. No sugar.' })
    if (p === '/app/dash/memory/forget') { const { id } = await req.json() as { id: string }; const i = memory.findIndex(m => m.id === id); if (i >= 0) memory.splice(i, 1); log('forget', id, i >= 0); return Response.json({ ok: i >= 0 }) }
    return new Response('not found', { status: 404 })
  },
  websocket: {
    open(ws) {
      sockets.add(ws); log('socket open')
      ws.send(JSON.stringify({ type: 'hello', acks: true, ...(old ? {} : { alerts: ['approval'], stop: true, ...(hearsWords ? { words: true } : {}) }), ...(Date.now() < showoffUntil ? { showoff: { until: new Date(showoffUntil).toISOString() } } : {}) }))
      ws.send(pinsFrame())
      for (const a of approvals.values()) ws.send(frame(a))
      if (browsing && !old) ws.send(browserFrame())
      if (!old) ws.send(ringFrame())
    },
    close(ws) {
      sockets.delete(ws); log('socket closed')
      // As otto-core does: a turn still being said or written down is dropped; one written down and not yet answered is
      // answered as a thread message only (Otto takes a few seconds), for whoever is connected by then and in history.
      const t = talks.get(ws); talks.delete(ws); notes.delete(ws)
      if (t) cuts.add(t.turn)
      if (t?.phase === 'mic') log('dropped the turn being said', t.turn)
      if (t?.phase === 'written') setTimeout(() => answer(t.turn), 3000)
    },
    message(ws, m) {
      try {
        const f = JSON.parse(String(m)); const op = f.op ?? (f.type === 'message' ? f.id : undefined)
        if (f.type === 'talk.audio') {   // the turn's audio: counted, not kept
          const t = talks.get(ws)
          if (t?.phase === 'mic' && ++t.audio === 8) drop(ws, 'speaking')
          return
        }
        if (f.type === 'talk.screen') {   // your screen: its size logged, never the picture
          log('frame talk.screen', f.off ? 'off' : `${f.width}x${f.height} ${Math.round(Buffer.from(f.image ?? '', 'base64').length / 1024)} KB jpeg=${String(f.image).startsWith('/9j/')}`)
          if (!old && (noscreen || (noimage && !f.off))) ws.send(JSON.stringify({ type: 'talk.error', turn: talks.get(ws)?.turn, error: 'unknown talk frame' }))
          return
        }
        if (typeof f.type === 'string' && f.type.startsWith('words.')) { if (hearsWords) words(ws, f); return }
        log('frame', String(m).slice(0, 300))
        if (!old && typeof f.type === 'string' && f.type.startsWith('talk.')) {
          const talk = talks.get(ws), turn = talk?.turn
          if (f.type === 'talk.start') { const t = crypto.randomUUID(); talks.set(ws, { turn: t, phase: 'mic', audio: 0 }); ws.send(JSON.stringify({ type: 'talk.ready', turn: t, sampleRate: 16000 })) }
          if (f.type === 'talk.cut') { if (turn) { cuts.add(turn); ws.send(JSON.stringify({ type: 'talk.cut', turn })) } }
          if (f.type === 'talk.stop') { if (turn) cuts.add(turn); talks.delete(ws) }
          if (f.type === 'talk.end' && talk?.phase === 'mic') {
            if (drop(ws, 'ended')) return
            const said = (t: Record<string, unknown>) => ws.send(JSON.stringify({ turn, ...t }))
            said({ type: 'talk.ending' }); said({ type: 'talk.final', text: noteText })
            takeIn(turn!, 'stream')
            ws.send(JSON.stringify({ type: 'echo', id: turn, text: noteText, ts: new Date().toISOString() }))
            said({ type: 'talk.accepted' })
            talk.phase = 'written'
            if (drop(ws, 'final')) return
            setTimeout(() => {
              if (!sockets.has(ws) || talks.get(ws) !== talk) return
              talk.phase = 'answering'
              said({ type: 'talk.text', text: answerText }); answer(turn!)
              void speak(ws, turn!)
            }, 500)
          }
          return
        }
        if (f.type === 'approval_alerted') { alerted.add(f.id); return }
        if (f.type === 'ring.phone') { if (!old && typeof f.on === 'boolean') setRing(f.on, 'from the app'); return }
        if (f.type === 'message' && typeof f.id === 'string') {
          rows.push({ dir: 'in', text: f.text ?? '', ts: new Date().toISOString(), id: f.id })
          if (process.env.TURN_ON_SEND) setTimeout(() => void turn(Number(process.env.TURN_ON_SEND), 1), 600)
        }
        if (f.type === 'tap' && typeof f.data === 'string') useCard(f.data, op, ws)
        if (f.type === 'stop') {
          // The turn ends: typing off, and a word in the thread about where it got to.
          for (const s of sockets) { s.send(JSON.stringify({ type: 'typing', on: false })); s.send(JSON.stringify({ type: 'todos', items: [] })) }
          for (const s of sockets) s.send(JSON.stringify({ type: 'message', id: crypto.randomUUID(), text: 'Stopped. Nothing was sent.', ts: new Date().toISOString() }))
        }
        if (f.type === 'approval') {
          const a = approvals.get(f.id)
          if (a && f.decision === 'approve' && f.scope === 'always' && typeof a.rule === 'string') rules.set(`rule:${a.id}`, { id: `rule:${a.id}`, label: a.rule, created: new Date().toISOString(), uses: 0 })
          approvals.delete(f.id); for (const s of sockets) s.send(JSON.stringify({ type: 'approval_done', id: f.id }))
          if (op) ws.send(JSON.stringify({ type: 'ack', id: op, ...(a ? {} : { gone: true }) }))
        } else if (op) ws.send(JSON.stringify({ type: 'ack', id: op }))
      } catch {}
    },
  },
})
log(`fake otto on 127.0.0.1:${port}, connect delay ${delay} ms${old ? ', today\'s server (no contract)' : ''}`)
