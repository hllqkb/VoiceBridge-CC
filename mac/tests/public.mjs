// Protocol tests for public access (the loopback listeners cloudflared forwards to) against a
// running dry-run instance started with a public host name, e.g.
//   dist/VoiceBridge.app/Contents/MacOS/VoiceBridge --dryrun --port 48760 --public-host vb.test &
// Run: node mac/tests/public.mjs <lan-ip>:48760
// It also starts a second dry-run copy (port + 10, no --public-host) for a moment to check that
// the public ports stay closed without public access. Never starts cloudflared.
import { execSync, spawn } from 'node:child_process';
import { readFileSync, mkdtempSync, rmSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import http from 'node:http';
import net from 'node:net';

const [ip, portText] = (process.argv[2] || '').split(':'), port = +portText;
if (!ip || !port) { console.error('usage: node mac/tests/public.mjs <lan-ip>:<port>'); process.exit(2); }
const HOST = 'vb.test', pubPort = port + 4, pubWS = port + 5;
const rd = k => execSync(`defaults read io.github.diegoyleowu.VoiceBridge ${k}`).toString().trim();
const sh = c => { try { return execSync(c, { stdio: ['ignore', 'pipe', 'ignore'] }).toString().trim(); } catch { return ''; } };
const logFile = process.env.VB_LOG || homedir() + '/Library/Logs/VoiceBridge-dryrun.log';   // VB_LOG: an instance started with --log
const logAt = readFileSync(logFile, 'utf8').length;
const logSince = at => readFileSync(logFile, 'utf8').slice(at);
const key = rd('pair-dryrun');
let pass = 0, fail = 0;
const ok = (name, cond, extra = '') => { cond ? pass++ : fail++; console.log((cond ? 'ok   ' : 'FAIL ') + name + (cond ? '' : ' ' + JSON.stringify(extra).slice(0, 300))); };
const sleep = ms => new Promise(r => setTimeout(r, ms));

// Plain node:http, because fetch does not let a test choose the Host header.
function req(p, { method = 'GET', path = '/', host = HOST, headers = {}, body, addr = '127.0.0.1' } = {}) {
  return new Promise(resolve => {
    const data = body == null ? null : Buffer.from(typeof body === 'string' ? body : JSON.stringify(body));
    const h = { Host: host, ...headers };
    if (data) { h['Content-Type'] = 'application/json'; h['Content-Length'] = data.length; }
    const r = http.request({ host: addr, port: p, method, path, headers: h, setHost: false }, res => {
      const chunks = []; res.on('data', c => chunks.push(c));
      res.on('end', () => { const text = Buffer.concat(chunks).toString(); let json = null; try { json = JSON.parse(text); } catch {} resolve({ status: res.statusCode, text, json }); });
    });
    r.on('error', e => resolve({ status: 0, error: e.code }));
    if (data) r.write(data);
    r.end();
  });
}
const api = (m, { k = key, origin, extra = {}, p = pubPort, host = HOST, addr } = {}) =>
  req(p, { method: 'POST', path: '/api', host, addr, headers: { 'X-Pair': k, ...(origin ? { Origin: origin } : {}), ...extra }, body: m });
// A WebSocket the way the page opens it through the tunnel: path /ws, Origin of the public page.
function ws(origin, { path = '/ws', p = pubWS, addr = '127.0.0.1' } = {}) {
  return new Promise(resolve => {
    const s = new WebSocket(`ws://${addr}:${p}${path}`, origin ? { headers: { Origin: origin } } : {});
    const waiting = new Map(); let n = 0;
    s.onmessage = e => { const m = JSON.parse(e.data); if (m.re != null && waiting.has(m.re)) { waiting.get(m.re)(m); waiting.delete(m.re); } };
    s.onopen = () => resolve({ s, call: m => new Promise(res => { const i = ++n; waiting.set(i, res); s.send(JSON.stringify({ ...m, n: i })); setTimeout(() => { if (waiting.delete(i)) res(null); }, 3000); }) });
    s.onerror = () => resolve(null);
  });
}
const tcpOpen = (addr, p) => new Promise(resolve => {
  const c = net.connect({ host: addr, port: p }); c.setTimeout(1500);
  c.on('connect', () => { c.destroy(); resolve(true); }); c.on('error', () => resolve(false)); c.on('timeout', () => { c.destroy(); resolve(false); });
});

// 1. The page and what it loads, only for the public host name.
let r = await req(pubPort);
ok('page with Host: vb.test -> 200', r.status === 200 && r.text.includes('<html'), r.status);
ok('Host is compared without case', (await req(pubPort, { host: 'VB.Test' })).status === 200);
ok('Host with a port -> 403', (await req(pubPort, { host: 'vb.test:80' })).status === 403);
ok('other Host -> 403', (await req(pubPort, { host: 'evil.test' })).status === 403);
ok('the LAN Host on the public listener -> 403', (await req(pubPort, { host: `${ip}:${port}` })).status === 403);
const assets = await Promise.all(['/sw.js', '/manifest.webmanifest', '/icon-192.png', '/icon-512.png', '/mic.png', '/ping'].map(path => req(pubPort, { path })));
ok('service worker, manifest, icons and /ping are served', assets.every(a => a.status === 200), assets.map(a => a.status));
ok('no CA certificate and no https setup page', (await req(pubPort, { path: '/ca.crt' })).status === 404 && (await req(pubPort, { path: '/setup' })).status === 404);
ok('page with a foreign Origin -> 403', (await req(pubPort, { headers: { Origin: 'https://evil.test' } })).status === 403);

// 2. /api works with the key, like on the LAN.
r = await api({ action: 'status' }, { origin: `https://${HOST}` });
ok('/api with the key and the https Origin -> 200', r.status === 200 && r.json && r.json.st && r.json.st.boot, r.status);
ok('/api with the key and no Origin -> 200', (await api({ action: 'status' })).status === 200);
ok('/api with the http Origin (dry-run only, for a test proxy) -> 200', (await api({ action: 'status' }, { origin: `http://${HOST}` })).status === 200);
const lanWrong = await api({ action: 'status' }, { k: 'wrong', p: port, host: `${ip}:${port}`, addr: ip });
r = await api({ action: 'status' }, { k: 'wrong', origin: `https://${HOST}` });
ok('/api with a wrong key is refused the same way as on the LAN', r.status === 403 && lanWrong.status === 403 && r.text === lanWrong.text, [r.status, lanWrong.status]);
ok('/api without a key -> 403', (await api({ action: 'status' }, { k: '' })).status === 403);
ok('/api with a foreign Origin -> 403', (await api({ action: 'status' }, { origin: 'https://evil.test' })).status === 403);
ok('/api with a look-alike Origin -> 403', (await api({ action: 'status' }, { origin: `https://${HOST}.evil.test` })).status === 403);
let at = logSince(0).length;
r = await api({ a: 'hello', ua: 'public-test', page: 'x' }, { origin: `https://${HOST}`, extra: { 'CF-Connecting-IP': '203.0.113.7' } });
await sleep(150);
ok('hello over /api: logged with the address Cloudflare saw, nothing remembered', r.status === 200 && r.json.ok && !('known' in r.json) && /hello ua="public-test".* via=public ip=203\.0\.113\.7/.test(logSince(at)), logSince(at).slice(-300));

// 3. Pairing by code and remembered phones are LAN-only.
for (const path of ['/pair', '/known']) {
  r = await req(pubPort, { method: 'POST', path, headers: { Origin: `https://${HOST}` }, body: path === '/pair' ? { code: rd('pairCode-dryrun') } : {} });
  ok(`${path} -> 403 with code "public"`, r.status === 403 && r.json && r.json.code === 'public' && !r.json.key, [r.status, r.text]);
}

// 4. The live channel on /ws.
let c = await ws(`http://${HOST}`);
let m = c && await c.call({ a: 'hello', key, ua: 'public-test-ws' });
ok('WebSocket on /ws with the page Origin and the key -> hello ok', !!(m && m.ok && m.st && !('known' in m)), m);
m = c && await c.call({ a: 'status' });
ok('then actions work as on the LAN', !!(m && m.st && m.code !== undefined));
c && c.s.close();
c = await ws(`https://${HOST}`);
m = c && await c.call({ a: 'hello', key: 'wrong-key' });
ok('WebSocket with a wrong key -> rescan', !!(m && m.code === 'rescan'), m);
c && c.s.close();
ok('WebSocket with a foreign Origin is rejected', (await ws('https://evil.test')) === null);
ok('WebSocket with no Origin is rejected', (await ws(null)) === null);
ok('WebSocket with the LAN Origin is rejected', (await ws(`http://${ip}:${port}`)) === null);
// A stranger can open the socket but not hold it: no key within 3 s (10 s outside the dry-run)
// and it is closed, and only 8 may wait for a key at once.
const closed = (s, ms) => new Promise(res => { if (s.readyState >= 2) return res(true); s.onclose = () => res(true); setTimeout(() => res(false), ms); });
await sleep(3200);   // bare TCP connections from the port checks of an earlier run count as waiting until they time out
const idle = await Promise.all(Array.from({ length: 8 }, () => ws(`https://${HOST}`)));
ok('8 connections may wait for a key', idle.every(Boolean));
const ninth = await ws(`https://${HOST}`);
ok('a ninth waiting connection is closed at once', ninth === null || await closed(ninth.s, 1000));
ok('a connection that never sends the key is closed', (await Promise.all(idle.filter(Boolean).map(x => closed(x.s, 5000)))).every(Boolean));
c = await ws(`https://${HOST}`);
m = c && await c.call({ a: 'hello', key, ua: 'public-test-ws' });
await new Promise(res => setTimeout(res, 4000));
m = c && await c.call({ a: 'status' });
ok('a connection that sent the key stays open', !!(m && m.st));
c && c.s.close();

// 5. No lockout over the internet, but the noise is logged sparingly.
at = logSince(0).length;
const burst = await Promise.all(Array.from({ length: 12 }, () => api({ action: 'status' }, { k: 'guess', origin: `https://${HOST}` })));
r = await api({ action: 'status' }, { origin: `https://${HOST}` });
await sleep(150);
const refusedLines = (logSince(at).match(/public: refused/g) || []).length;
ok('12 wrong keys: all refused, the right key still works', burst.every(b => b.status === 403) && r.status === 200);
ok('wrong keys are logged at most once per 10 s', refusedLines <= 1, refusedLines);

// 6. The LAN listeners are as before.
ok('the LAN listener refuses Host: vb.test', (await req(port, { addr: ip, host: HOST })).status === 403);
ok('the LAN listener refuses /api with Host: vb.test, even with the key', (await api({ action: 'status' }, { p: port, addr: ip, host: HOST })).status === 403);
ok('the LAN page still answers on its own Host', (await req(port, { addr: ip, host: `${ip}:${port}` })).status === 200);
ok('the LAN WebSocket still refuses the public Origin', (await ws(`https://${HOST}`, { p: port + 1, addr: ip, path: '/' })) === null);
ok('public ports are not reachable on the LAN address', !(await tcpOpen(ip, pubPort)) && !(await tcpOpen(ip, pubWS)));
ok('public ports are reachable on loopback', (await tcpOpen('127.0.0.1', pubPort)) && (await tcpOpen('127.0.0.1', pubWS)));

// 7. Without --public-host (and with publicOn-dryrun unset) the public ports stay closed.
const publicOnSet = sh('defaults read io.github.diegoyleowu.VoiceBridge publicOn-dryrun') === '1';
const self = sh(`pgrep -f '[V]oiceBridge.*--dryrun.*--port ${port}'`).split('\n')[0];
const binary = self && sh(`ps -o comm= -p ${self}`);
if (publicOnSet || !binary) {
  console.log(`skip second copy (${publicOnSet ? 'publicOn-dryrun is set' : 'binary not found'})`);
} else {
  const p2 = port + 10, dir = mkdtempSync(join(tmpdir(), 'vb-public-test-'));
  const child = spawn(binary, ['--dryrun', '--port', String(p2), '--data-dir', dir, '--log', join(dir, 'log')], { stdio: 'ignore' });
  let up = false;
  for (let i = 0; i < 40 && !up; i++) { await sleep(150); up = await tcpOpen(ip, p2); }
  ok('a copy without --public-host serves the LAN', up);
  ok('... and keeps the public ports closed', !(await tcpOpen('127.0.0.1', p2 + 4)) && !(await tcpOpen('127.0.0.1', p2 + 5)));
  child.kill('SIGTERM');
  await sleep(300);
  rmSync(dir, { recursive: true, force: true });
}

await sleep(200);
const log = logSince(logAt);
ok('the key never reaches the log', !log.includes(key));
ok('the dry-run never starts cloudflared', !/tunnel: started cloudflared/.test(log));
console.log(`${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
