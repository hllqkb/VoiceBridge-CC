// Protocol tests for remembered phones against a running dry-run instance started with
// a short lockout, e.g. `--dryrun --port 48760 --lockout-seconds 3`. The dry-run never reads
// the real ARP table: the test tells it which hardware address its own IP "has".
// Run: NODE_EXTRA_CA_CERTS="$HOME/Library/Application Support/VoiceBridge-dryrun/ca.crt" node mac/tests/known.mjs <lan-ip>:<port>
import { execSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
const [host, portText] = (process.argv[2] || '').split(':'), port = +portText;
const rd = k => execSync(`defaults read io.github.diegoyleowu.VoiceBridge ${k}`).toString().trim();
const logFile = process.env.VB_LOG || homedir() + '/Library/Logs/VoiceBridge-dryrun.log';   // VB_LOG: an instance started with --log
const logAt = readFileSync(logFile, 'utf8').length;
let pass = 0, fail = 0;
const ok = (name, cond, extra = '') => { cond ? pass++ : fail++; console.log((cond ? 'ok   ' : 'FAIL ') + name + (cond ? '' : ' ' + JSON.stringify(extra))); };
const sleep = ms => new Promise(r => setTimeout(r, ms));
const H = `http://${host}:${port}`;
const known = (headers = {}) => fetch(H + '/known', { method: 'POST', headers: { 'Content-Type': 'application/json', ...headers }, body: '{}' });
let misses = 0;                                  // the limit counts misses over the last minute, across the whole run
const kj = async () => { const r = await (await known()).json(); if (r.code === 'unknown') misses++; return r; };
let key = rd('pair-dryrun');
const api = m => fetch(H + '/api', { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Pair': key }, body: JSON.stringify(m) }).then(r => r.json());
const UA = 'Mozilla/5.0 (Linux; Android 14; Pixel 8 Build/UQ1A) Chrome/159 Mobile';
function hello(ua = UA) {
  return new Promise((res, rej) => {
    const ws = new WebSocket(`ws://${host}:${port + 1}/`);
    ws.onopen = () => ws.send(JSON.stringify({ a: 'hello', key, ua, n: 1 }));
    ws.onmessage = e => { const m = JSON.parse(e.data); if (m.re === 1) { ws.close(); res(m); } };
    ws.onerror = () => rej(new Error('ws error'));
  });
}
const A = 'aa:bb:cc:dd:ee:01', B = 'aa:bb:cc:dd:ee:02';
const arp = mac => api({ a: 'debug', arp: mac ? { [host]: mac } : {} });
// Clean slate: a pairing reset forgets every phone (and changes the key).
await api({ a: 'debug', reset: true }); await sleep(200); key = rd('pair-dryrun');
await sleep(3200);                               // let any lock from an earlier run pass

await arp(null);
let r = await kj();
ok('no ARP entry for the requester: no key', r.code === 'unknown' && !r.key, r);
let h = await hello();
ok('hello without a resolvable address is not remembered', h.ok && h.known === false, { known: h.known });
await arp('ff:ff:ff:ff:ff:ff');
h = await hello();
ok('a broadcast address is never remembered', h.known === false);
await arp(A);
r = await kj();
ok('address seen but never paired: no key', r.code === 'unknown' && !r.key, r);
h = await hello();
ok('an authenticated hello remembers the phone', h.ok && h.known === true);
r = await kj();
ok('remembered address gets the key without a code', r.ok === true && r.code === 'known' && r.key === key, { code: r.code });
ok('the returned key works', (await api({ action: 'status' })).st !== undefined);
await arp('A:B:C:D:E:1'.replace(/[A-E]/g, c => c + c));   // same address, written unpadded: aa:bb:cc:dd:ee:1
r = await kj();
ok('address is compared in normalised form', r.ok === true, r);
await arp(B);
r = await kj();
ok('another hardware address on the same IP: no key', r.code === 'unknown' && !r.key, r);
ok('foreign origin -> 403', (await known({ Origin: 'http://evil.example' })).status === 403);
ok('own origin ok', (await known({ Origin: H })).status === 200); misses++;
await arp(A);
await api({ a: 'debug', forget: A });
r = await kj();
ok('forgotten phone: no key', r.code === 'unknown' && !r.key, r);
await hello('Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)');
r = await kj();
ok('pairing again remembers it again', r.ok === true);
// Reset pairing forgets everything.
const oldKey = key;
await api({ a: 'debug', reset: true }); await sleep(200); key = rd('pair-dryrun');
r = await kj();
ok('reset pairing: new key and the phone is forgotten', key !== oldKey && r.code === 'unknown' && !r.key, r);
// Rate limit: ten misses within a minute close the door, also for a remembered phone.
await sleep(3200);
await hello();                                   // remembered again under the new key
await arp(B);
const left = 10 - misses;
let codes = [];
for (let i = 0; i < left; i++) codes.push((await kj()).code);
ok(`misses are answered as misses up to the tenth within a minute (${left} left here)`, left > 0 && codes.every(c => c === 'unknown'), codes);
r = await kj();
ok('then lookups are refused for a while', r.code === 'known_locked' && r.wait >= 1 && !r.key, r);
await arp(A);
r = await kj();
ok('a remembered phone is refused too while locked', r.code === 'known_locked' && !r.key, r);
await sleep(3300);
r = await kj();
ok('after the lock the remembered phone gets its key again', r.ok === true && r.key === key, { code: r.code });
// Over https as well (other origin, same answer). Needs NODE_EXTRA_CA_CERTS pointing at the dry-run CA.
r = await (await fetch(`https://${host}:${port + 2}/known`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{}' })).json();
ok('the https origin gets the same answer', r.ok === true && r.key === key);
await sleep(200);
const log = readFileSync(logFile, 'utf8').slice(logAt);
ok('log: hits and misses with a short hash', /known-phone lookup from \S+: hit #[0-9a-f]{6}/.test(log) && /known-phone lookup from \S+: miss/.test(log) && /remembered phone #[0-9a-f]{6} \(Pixel 8 \(Android\)\)/.test(log));
ok('log never holds a key or a full hardware address', !log.includes(key) && !log.includes(oldKey) && !log.toLowerCase().includes(A) && !log.toLowerCase().includes(B));
await arp(null); await api({ a: 'debug', reset: true });
console.log(`${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
