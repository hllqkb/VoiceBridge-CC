// Protocol tests against a running dry-run instance (no real keys are pressed).
// Start one:  dist/VoiceBridge.app/Contents/MacOS/VoiceBridge --dryrun --port 48700
// Then run:   node mac/tests/protocol.mjs <lan-ip>:48700
// Needs Node 22+ (built-in WebSocket). Reads the dry-run pairing key from user defaults
// and counts pressed keys in the dry-run log.
import {execSync} from 'node:child_process';
import {readFileSync} from 'node:fs';
import {homedir} from 'node:os';

const host = process.argv[2];
if (!host) { console.error('usage: node mac/tests/protocol.mjs <lan-ip>:<port>'); process.exit(2); }
const [ip, port] = host.split(':');
const key = execSync('defaults read io.github.diegoyleowu.VoiceBridge pair-dryrun').toString().trim();
const logPath = process.env.VB_LOG || homedir() + '/Library/Logs/VoiceBridge-dryrun.log';   // VB_LOG: an instance started with --log
const logSize = () => readFileSync(logPath, 'utf8').length;
const logSince = at => readFileSync(logPath, 'utf8').slice(at);
const returns = text => (text.match(/^.*DRY .* keys: .*return.*$/gm) || []).length;

let seq = 0;
const waiting = new Map();
function open() {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(`ws://${ip}:${+port + 1}/`);
    ws.onmessage = e => { const m = JSON.parse(e.data); if (m.re != null && waiting.has(m.re)) { waiting.get(m.re)(m); waiting.delete(m.re); } };
    ws.onopen = () => resolve(ws);
    ws.onerror = reject;
  });
}
const call = (ws, m) => new Promise(resolve => { const n = ++seq; waiting.set(n, resolve); ws.send(JSON.stringify({...m, n})); });
const pause = ms => new Promise(r => setTimeout(r, ms));

let passed = 0, failed = 0;
function expect(name, ok, detail = '') {
  if (ok) { passed++; console.log('ok   ' + name); } else { failed++; console.log('FAIL ' + name + (detail ? ': ' + detail : '')); }
}
let idn = 0;
const id = () => 'proto-' + Date.now().toString(36) + '-' + (++idn);

let ws = await open();
expect('hello', (await call(ws, {a: 'hello', key, ua: 'protocol-test'})).ok === true);
const reset = async extra => { await call(ws, {a: 'debug', trusted: true, pid: 4242, name: 'DryRunApp', bid: 'test.dryrun.app', win: 1, ...extra}); await call(ws, {a: 'new', id: id()}); };

// 1. Enter with no session and no draft: pressed in the frontmost app.
await reset();
let at = logSize();
let r = await call(ws, {a: 'enter', id: id(), sid: ''});
await pause(100);
expect('enter without a session is pressed', r.ok === true && r.code === 'enter_pressed' && returns(logSince(at)) === 1, JSON.stringify(r).slice(0, 200));

// 2. Enter carrying a draft, no session: draft pasted, then Return, then the entry is in history.
await reset();
at = logSize();
r = await call(ws, {a: 'enter', id: id(), sid: '', text: '你好 world'});
await pause(100);
let log = logSince(at);
expect('enter with a draft pastes then presses Return', r.ok === true && /keys: paste .*return/.test(log), log.slice(0, 300));
expect('enter with a draft ends in history as sent', (r.hist || []).some(h => h.text === '你好 world' && h.reason === 'entered'));
expect('enter with a draft leaves no open session', !r.st.sess);

// 3. Enter with a session open (as before): Return pressed, session closed.
await reset();
r = await call(ws, {a: 'paste', id: id(), text: 'abc'});
const sid = r.sid;
at = logSize();
r = await call(ws, {a: 'enter', id: id(), sid});
await pause(100);
expect('enter in a session is pressed and closes it', r.ok && !r.st.sess && returns(logSince(at)) === 1 && (r.hist || []).some(h => h.sid === sid && h.reason === 'entered'));

// 4. Session open plus a draft: the draft is appended to the same entry before Return.
await reset();
r = await call(ws, {a: 'paste', id: id(), text: 'abc'});
const sid2 = r.sid;
r = await call(ws, {a: 'enter', id: id(), sid: sid2, text: 'def'});
await pause(100);
expect('draft joins the open entry before Return', (r.hist || []).some(h => h.sid === sid2 && h.text === 'abcdef' && h.reason === 'entered'));

// 5. A phone that still shows an old session id: Enter is pressed anyway.
await reset();
at = logSize();
r = await call(ws, {a: 'enter', id: id(), sid: 'stale-sid'});
await pause(100);
expect('stale session id does not block Enter', r.ok && returns(logSince(at)) === 1);

// 6. No Accessibility: nothing pressed, clear code; a draft goes to the clipboard.
await reset({trusted: false});
at = logSize();
r = await call(ws, {a: 'enter', id: id(), sid: ''});
expect('no Accessibility: enter_no_ax, nothing pressed', !r.ok && r.code === 'enter_no_ax' && returns(logSince(at)) === 0);
r = await call(ws, {a: 'enter', id: id(), sid: '', text: 'keep me'});
expect('no Accessibility with a draft: copied to the clipboard', r.code === 'enter_no_ax' && r.copied === true && /DRY clipboard only: "keep me"/.test(logSince(at)));

// 7. Blocked frontmost app (Finder): nothing pressed, says which app.
await reset({bid: 'com.apple.finder', name: 'Finder'});
at = logSize();
r = await call(ws, {a: 'enter', id: id(), sid: ''});
expect('blocked app: enter_blocked with its name', !r.ok && r.code === 'enter_blocked' && r.arg === 'Finder' && returns(logSince(at)) === 0);

// 8. Queued on the phone while offline, resent after reconnecting: pressed exactly once.
await reset();
const queued = id();
at = logSize();
const first = call(ws, {a: 'enter', id: queued, sid: '', text: 'queued'});
ws.close();                                   // connection lost before the reply arrives
await pause(300);
ws = await open();
await call(ws, {a: 'hello', key, ua: 'protocol-test'});
r = await call(ws, {a: 'enter', id: queued, sid: '', text: 'queued', try: 1});
await pause(150);
expect('resent Enter after a reconnect is pressed once', r.ok === true && returns(logSince(at)) === 1, `returns=${returns(logSince(at))}`);
void first;

// 9. The phone keyboard's clear-all arrives as an edit to empty text: only backspaces, entry stays open.
await reset();
r = await call(ws, {a: 'paste', id: id(), text: '清空前的文字 abc'});
const liveSid = r.st.sess.sid;
at = logSize();
r = await call(ws, {a: 'edit', id: id(), sid: liveSid, base: r.st.sess.v, text: ''});
await pause(150);
expect('edit to empty: backspace only, entry stays open and empty', r.ok === true && r.st.sess && r.st.sess.sid === liveSid && r.st.sess.text === '' && /keys: backspace x10 \| field=""/.test(logSince(at)), logSince(at).trim().slice(-160));
r = await call(ws, {a: 'paste', id: id(), text: '接着说'});
expect('dictating continues in the same entry', r.ok === true && r.st.sess.sid === liveSid && r.st.sess.text === '接着说');

// 10. VoiceBridge's own window in front (it has a Dock icon): nothing typed, nothing pressed, nothing copied.
await reset({pid: 4300, name: 'VoiceBridge', bid: 'io.github.diegoyleowu.VoiceBridge'});
r = await call(ws, {a: 'status'});
expect('own window in front: status says so', r.code === 'self_front' && r.ready === false && r.target === 'VoiceBridge', JSON.stringify(r).slice(0, 200));
at = logSize();
r = await call(ws, {a: 'paste', id: id(), text: 'not into myself'});
expect('own window in front: paste refused, no session', !r.ok && r.code === 'self_front' && !r.st.sess, JSON.stringify(r).slice(0, 200));
r = await call(ws, {a: 'enter', id: id(), sid: '', text: 'nor this'});
const own = await call(ws, {a: 'enter', id: id(), sid: ''});
await pause(100);
log = logSince(at);
expect('own window in front: Enter refused, with or without a draft', r.code === 'self_front' && own.code === 'self_front' && !own.ok);
expect('own window in front: no keys, no clipboard', !/DRY .* keys:/.test(log) && !/clipboard only/.test(log), log.slice(0, 300));

await reset();
ws.close();
console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
