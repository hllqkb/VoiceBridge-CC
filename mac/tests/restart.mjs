// Protocol test for the restart action against a running dry-run instance.
// The instance really quits and relaunches itself with the same arguments; other
// copies of the app (for example the one in /Applications) must not be touched.
// Run: node mac/tests/restart.mjs <lan-ip>:<port>
import { execSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
const [host, portText] = (process.argv[2] || '').split(':'), port = +portText;
const key = execSync('defaults read io.github.diegoyleowu.VoiceBridge pair-dryrun').toString().trim();
const logFile = process.env.VB_LOG || homedir() + '/Library/Logs/VoiceBridge-dryrun.log';   // VB_LOG: an instance started with --log
let pass = 0, fail = 0;
const ok = (name, cond, extra = '') => { cond ? pass++ : fail++; console.log((cond ? 'ok   ' : 'FAIL ') + name + (cond ? '' : ' ' + JSON.stringify(extra))); };
const sleep = ms => new Promise(r => setTimeout(r, ms));
const pids = pattern => { try { return execSync(`pgrep -f '${pattern}'`).toString().trim().split('\n').filter(Boolean); } catch { return []; } };
function open() {
  return new Promise((res, rej) => {
    const ws = new WebSocket(`ws://${host}:${port + 1}/`);
    const waiting = new Map(); let n = 0; ws.closed = false;
    ws.onmessage = e => { const m = JSON.parse(e.data); if (m.re != null) { waiting.get(m.re)?.(m); waiting.delete(m.re); } };
    ws.req = m => new Promise(r => { const k = ++n; waiting.set(k, r); ws.send(JSON.stringify({ ...m, n: k })); });
    ws.onclose = () => { ws.closed = true; };
    ws.onopen = () => res(ws); ws.onerror = () => rej(new Error('ws error'));
  });
}
const others = pids('[/]Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge');
const mine = pids(`[V]oiceBridge.*--dryrun.*--port ${port}`);
ok('one dry-run instance on this port before', mine.length === 1, mine);

const unauth = await open();
let r = await unauth.req({ a: 'restart' });
ok('restart needs the pairing key', r.code === 'rescan', r);
await sleep(400);
ok('unauthenticated request restarted nothing', pids(`[V]oiceBridge.*--dryrun.*--port ${port}`).join() === mine.join());

const ws = await open();
const hello = await ws.req({ a: 'hello', key });
await ws.req({ a: 'set', phrases: ['restart-test-phrase'] });
const logAt = readFileSync(logFile, 'utf8').length;
const t0 = Date.now();
r = await ws.req({ a: 'restart' });
ok('restart is acknowledged before the app quits', r.ok === true && r.code === 'restarting', r);
r = await ws.req({ a: 'restart' });
ok('a second request while restarting is harmless', r.ok === true && r.code === 'restarting', r);
for (let i = 0; i < 50 && !ws.closed; i++) await sleep(100);
ok('connection drops when the app quits', ws.closed);

let back = null, ws2 = null;
for (let i = 0; i < 60 && !back; i++) {
  await sleep(250);
  try { ws2 = await open(); const h = await ws2.req({ a: 'hello', key }); if (h.ok) back = h; } catch {}
}
const took = Date.now() - t0;
ok('app is back and the same pairing key still works', !!back, { took });
ok('it is a new launch (boot id changed)', back && back.st.boot !== hello.st.boot);
ok('back within 10 s', took < 10000, { took });
ok('settings kept across the restart', back && back.st.phr.join() === 'restart-test-phrase', back?.st.phr);
const now = pids(`[V]oiceBridge.*--dryrun.*--port ${port}`);
ok('exactly one instance on this port, with a new pid', now.length === 1 && now[0] !== mine[0], { before: mine, now });
ok('other copies of the app untouched', pids('[/]Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge').join() === others.join());
const log = readFileSync(logFile, 'utf8').slice(logAt);
ok('log: request with its source', /restart requested from phone: relaunching VoiceBridge\.app args=.*--dryrun.*--port \d+.*--quiet/.test(log), log.slice(0, 300));
ok('log: exactly one relaunch, still dry-run on the same port', (log.match(/ launch version=/g) || []).length === 1 && new RegExp(`launch version=\\S+ port=${port} .*dryrun=true`).test(log));
await ws2.req({ a: 'set', phrases: ['继续', '可以归档吗', '好的，开干'] });
console.log(`${pass} passed, ${fail} failed (restart took ${took} ms)`);
process.exit(fail ? 1 : 0);
