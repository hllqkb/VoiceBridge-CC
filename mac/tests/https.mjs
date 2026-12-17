import { execSync } from 'node:child_process';
// Protocol tests for https/wss and quick phrases against a running dry-run instance.
// Run: NODE_EXTRA_CA_CERTS="$HOME/Library/Application Support/VoiceBridge-dryrun/ca.crt" node mac/tests/https.mjs <lan-ip>:<port>
const [host, portText] = (process.argv[2] || '').split(':'), port = +portText;
const rd = k => execSync(`defaults read io.github.diegoyleowu.VoiceBridge ${k}`).toString().trim();
const key = rd('pair-dryrun');
let pass = 0, fail = 0;
const ok = (name, cond, extra = '') => { cond ? pass++ : fail++; console.log((cond ? 'ok   ' : 'FAIL ') + name + (cond ? '' : ' ' + JSON.stringify(extra))); };
const sleep = ms => new Promise(r => setTimeout(r, ms));
function open(secure) {
  return new Promise((res, rej) => {
    const ws = new WebSocket(secure ? `wss://${host}:${port + 3}/` : `ws://${host}:${port + 1}/`);
    const waiting = new Map(); let n = 0; ws.pushes = [];
    ws.onmessage = e => { const m = JSON.parse(e.data); if (m.re != null) { waiting.get(m.re)?.(m); waiting.delete(m.re); } else ws.pushes.push(m); };
    ws.req = m => new Promise(r => { const k = ++n; waiting.set(k, r); ws.send(JSON.stringify({ ...m, n: k })); });
    ws.onopen = () => res(ws); ws.onerror = () => rej(new Error('ws error'));
  });
}
const api = (base, m, headers = {}) => fetch(`${base}/api`, { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Pair': key, ...headers }, body: JSON.stringify(m) });
const H = `http://${host}:${port}`, T = `https://${host}:${port + 2}`;
let id = 0; const nid = () => 'q' + Date.now() + '-' + (++id);

// --- https / wss ---
let r = await fetch(H + '/'); let body = await r.text();
ok('http / is the app (plain http is the default)', r.status === 200 && body.includes('id="draft"'));
r = await fetch(H + '/setup'); body = await r.text();
ok('http /setup is the https setup page', r.status === 200 && body.includes('id="download"') && !body.includes('id="draft"'));
r = await fetch(H + '/app'); body = await r.text();
ok('http /app still works for old links', body.includes('id="draft"'));
r = await fetch(T + '/'); body = await r.text();
ok('https / is the app', r.status === 200 && body.includes('id="draft"') && body.includes('rel="manifest"'));
r = await fetch(H + '/ca.crt');
ok('CA download: MIME and attachment', r.headers.get('content-type') === 'application/x-x509-ca-cert' && /attachment/.test(r.headers.get('content-disposition')));
r = await fetch(H + '/ca.crt?inline=1');
ok('CA inline variant has no attachment header', !r.headers.get('content-disposition'));
r = await fetch(T + '/ping');
ok('https /ping allows the http origin (CORS)', r.headers.get('access-control-allow-origin') === H && (await r.json()).ok);
r = await fetch(T + '/sw.js'); body = await r.text();
ok('service worker never handles non-GET or /api', body.includes("r.method!=='GET'") && !body.includes('/api') && /javascript/.test(r.headers.get('content-type')));
r = await fetch(T + '/manifest.webmanifest'); const man = await r.json();
ok('manifest: standalone, start_url /, 192 and 512 icons', man.display === 'standalone' && man.start_url === '/' && man.icons.some(i => i.sizes === '192x192') && man.icons.some(i => i.sizes === '512x512'));
ok('https /api with key', (await api(T, { action: 'status' })).status === 200);
ok('https /api wrong key -> 403', (await api(T, { action: 'status' }, { 'X-Pair': 'x' })).status === 403);
ok('https /api accepts https origin', (await api(T, { action: 'status' }, { Origin: T })).status === 200);
ok('https /api rejects foreign origin', (await api(T, { action: 'status' }, { Origin: 'https://evil.example' })).status === 403);
r = await (await fetch(T + '/pair', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ code: rd('pairCode-dryrun') }) })).json();
ok('pair by code over https', r.ok && r.key === key, { code: r.code });
const ws = await open(true);
let h = await ws.req({ a: 'hello', key, caps: { sec: 1, wl: 1 } });
ok('wss hello', h.ok && h.st.tls === true && Array.isArray(h.st.phr), h);
const plain = await open(false); await plain.req({ a: 'hello', key });

// --- quick phrases ---
await ws.req({ a: 'set', phrases: ['继续', '可以归档吗', '好的，开干'] });
r = await ws.req({ a: 'set', phrases: ['  好的  ', '', '好的', 'x'.repeat(300), 7, ...Array.from({ length: 20 }, (_, i) => 'p' + i)] });
ok('phrases cleaned: trimmed, no empty/duplicate/non-string, 200 chars, max 12', r.st.phr.length === 12 && r.st.phr[0] === '好的' && r.st.phr[1].length === 200 && r.st.phr[2] === 'p0', r.st.phr);
await sleep(150);
ok('other phone gets the new list pushed', plain.pushes.some(p => p.ev === 'st' && p.st.phr.length === 12));
r = await ws.req({ a: 'set', phrases: ['继续', '第二条\n两行', '好的，开干'] });
ok('reorder/replace keeps order and newlines', JSON.stringify(r.st.phr) === JSON.stringify(['继续', '第二条\n两行', '好的，开干']), r.st.phr);
ok('stored on the Mac', execSync('defaults read io.github.diegoyleowu.VoiceBridge phrases-dryrun').toString().includes('\\U7ee7\\U7eed'));
r = await ws.req({ a: 'set', phrases: [] });
ok('empty list allowed', r.st.phr.length === 0);
await ws.req({ a: 'set', phrases: ['继续', '可以归档吗', '好的，开干'] });

// --- a phrase is sent with the Enter action: text, then Return, as one operation ---
await ws.req({ a: 'debug', pid: 4242, name: 'DryRunApp', bid: 'test.dryrun.app', win: 1, trusted: true });
await ws.req({ a: 'new', id: nid() });
r = await ws.req({ a: 'enter', id: nid(), sid: '', text: '继续' });
ok('phrase with no open entry: typed, Enter pressed, entry closed as entered', r.ok && r.code === 'enter_pressed' && !r.st.sess && r.hist.at(-1).text === '继续' && r.hist.at(-1).reason === 'entered', r);
r = await ws.req({ a: 'paste', id: nid(), text: '草稿' });
const sid = r.st.sess.sid;
const pid = nid();
r = await ws.req({ a: 'enter', id: pid, sid, text: '继续' });
ok('phrase appends to the open entry, then sends it', r.code === 'enter_pressed' && r.hist.at(-1).sid === sid && r.hist.at(-1).text === '草稿继续', r.hist?.at(-1));
const again = await ws.req({ a: 'enter', id: pid, sid, text: '继续' });
ok('retry with the same id does not send twice', again.code === 'enter_pressed' && again.hist.length === r.hist.length);
await ws.req({ a: 'debug', bid: 'com.apple.finder', name: 'Finder' });
r = await ws.req({ a: 'enter', id: nid(), sid: '', text: '继续' });
ok('blocked app: no Enter, phrase only copied', r.code === 'enter_blocked' && r.copied === true && !r.st.sess, r);
await ws.req({ a: 'debug', bid: 'test.dryrun.app', name: 'DryRunApp' });
console.log(`${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
