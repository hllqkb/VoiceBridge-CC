// Phone page tests: the real page in headless Google Chrome against a running dry-run
// instance (no real keys are pressed). Checks what the page sends by reading the
// dry-run log, where every replayed edit is written with the resulting text field.
// Start one:  dist/VoiceBridge.app/Contents/MacOS/VoiceBridge --dryrun --port 48700
// Then run:   node mac/tests/page.mjs <lan-ip>:48700
// With --public-host vb.test on the instance it also opens the page the way the tunnel serves it:
// http://vb.test/ through a small local proxy standing in for cloudflared (/ws to port+5, the rest to port+4).
// Needs Node 22+ and Google Chrome (or set CHROME to another Chromium binary).
import {execSync, spawn} from 'node:child_process';
import {readFileSync, existsSync, mkdtempSync, rmSync} from 'node:fs';
import {homedir, tmpdir} from 'node:os';
import {join} from 'node:path';
import net from 'node:net';

const host = process.argv[2];
if (!host) { console.error('usage: node mac/tests/page.mjs <lan-ip>:<port>'); process.exit(2); }
const [ip, port] = host.split(':');
const key = execSync('defaults read io.github.diegoyleowu.VoiceBridge pair-dryrun').toString().trim();
const logPath = process.env.VB_LOG || homedir() + '/Library/Logs/VoiceBridge-dryrun.log';   // VB_LOG: an instance started with --log
const logSize = () => readFileSync(logPath, 'utf8').length;
const logSince = at => readFileSync(logPath, 'utf8').slice(at);
const dryKeys = text => (text.match(/DRY \S+ keys: .*$/gm) || []).map(l => l.replace(/^DRY \S+ keys: /, ''));
const pause = ms => new Promise(r => setTimeout(r, ms));

let passed = 0, failed = 0;
function expect(name, ok, detail = '') {
  if (ok) { passed++; console.log('ok   ' + name); } else { failed++; console.log('FAIL ' + name + (detail ? ': ' + String(detail).slice(0, 400) : '')); }
}

// ---- The test's own connection, for the dry-run debug hook ----
let seq = 0;
const waiting = new Map();
const ctl = await new Promise((resolve, reject) => {
  const ws = new WebSocket(`ws://${ip}:${+port + 1}/`);
  ws.onmessage = e => { const m = JSON.parse(e.data); if (m.re != null && waiting.has(m.re)) { waiting.get(m.re)(m); waiting.delete(m.re); } };
  ws.onopen = () => resolve(ws);
  ws.onerror = reject;
});
const call = m => new Promise(resolve => { const n = ++seq; waiting.set(n, resolve); ctl.send(JSON.stringify({...m, n})); });
await call({a: 'hello', key, ua: 'page-test'});
let idn = 0;
const id = () => 'page-' + Date.now().toString(36) + '-' + (++idn);
let win = 1;
const front = extra => call({a: 'debug', trusted: true, pid: 4242, name: 'DryRunApp', bid: 'test.dryrun.app', win, ...extra});
await front();
await call({a: 'new', id: id()});

// ---- Stand-in for cloudflared, when the instance has public access (--public-host vb.test) ----
const tcpOpen = p => new Promise(resolve => { const c = net.connect({host: '127.0.0.1', port: p}); c.on('connect', () => { c.destroy(); resolve(true); }); c.on('error', () => resolve(false)); });
const hasPublic = await tcpOpen(+port + 4);
let proxy = null, proxyPort = 0;
if (hasPublic) {
  proxy = net.createServer(client => {
    client.once('data', first => {
      const up = net.connect({host: '127.0.0.1', port: /^GET \/ws[ ?]/.test(first.toString('latin1', 0, 12)) ? +port + 5 : +port + 4}, () => { up.write(first); client.pipe(up); up.pipe(client); });
      up.on('error', () => client.destroy()); client.on('error', () => up.destroy());
    });
  });
  await new Promise(r => proxy.listen(0, '127.0.0.1', r));
  proxyPort = proxy.address().port;
}

// ---- Headless Chrome over the DevTools protocol ----
const chrome = process.env.CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const profile = mkdtempSync(join(tmpdir(), 'vb-page-test-'));
const proc = spawn(chrome, ['--headless=new', '--remote-debugging-port=0', '--user-data-dir=' + profile, '--no-first-run',
  '--no-default-browser-check', '--lang=zh-CN', ...(proxyPort ? [`--host-resolver-rules=MAP vb.test:80 127.0.0.1:${proxyPort}`] : []), 'about:blank'], {stdio: 'ignore'});
let cdp = null;
function quit(code) {
  try { proxy && proxy.close(); } catch {}
  try { cdp && cdp.close(); } catch {}
  try { proc.kill(); } catch {}
  setTimeout(() => { try { rmSync(profile, {recursive: true, force: true}); } catch {} ctl.close(); process.exit(code); }, 300);
}
let devPort = 0;
for (let i = 0; i < 100 && !devPort; i++) {
  await pause(100);
  const f = join(profile, 'DevToolsActivePort');
  if (existsSync(f)) devPort = +readFileSync(f, 'utf8').split('\n')[0];
}
if (!devPort) { console.error('Chrome did not start: ' + chrome); quit(2); }
const targets = await (await fetch(`http://127.0.0.1:${devPort}/json/list`)).json();
const pageTarget = targets.find(t => t.type === 'page');
cdp = await new Promise((resolve, reject) => { const s = new WebSocket(pageTarget.webSocketDebuggerUrl); s.onopen = () => resolve(s); s.onerror = reject; });
let cseq = 0;
const cwait = new Map();
// Every request and WebSocket the page opens, for the public-mode checks.
const requests = [];
cdp.onmessage = e => {
  const m = JSON.parse(e.data);
  if (m.id && cwait.has(m.id)) { cwait.get(m.id)(m); cwait.delete(m.id); }
  else if (m.method === 'Network.requestWillBeSent') requests.push(m.params.request.url);
  else if (m.method === 'Network.webSocketCreated') requests.push(m.params.url);
};
const send = (method, params = {}) => new Promise(resolve => { const n = ++cseq; cwait.set(n, resolve); cdp.send(JSON.stringify({id: n, method, params})); });
// Runs an expression in the page (top-level bindings such as `live` and `Q` are visible).
async function page(expr) {
  const r = await send('Runtime.evaluate', {expression: expr, returnByValue: true, awaitPromise: true});
  if (r.result && r.result.exceptionDetails) throw new Error(expr + ' -> ' + JSON.stringify(r.result.exceptionDetails).slice(0, 300));
  return r.result && r.result.result ? r.result.result.value : undefined;
}
const settle = async () => {
  for (let i = 0; i < 100; i++) { if (await page('!Q.length&&!pumping')) break; await pause(50); }
  await pause(200);
};
// What a dictation or a keyboard edit does to the box: new value, then an input event.
const typeBox = text => page(`(()=>{before=box.value;box.value=${JSON.stringify(text)};box.dispatchEvent(new Event('input'))})()`);
const tap = btn => page(`el(${JSON.stringify(btn)}).click()`);
const view = () => page(`({box:box.value,label:el('paste').textContent,line:el('segLine').hidden?'':el('segText').textContent,cls:el('segLine').className,
  enterOff:el('send').disabled,live:live&&{sid:live.sid,text:live.text},msg:el('msg').textContent,hist:hist.slice(0,3).map(h=>({text:h.text,reason:h.reason})),sess:st&&st.sess?st.sess.text:null})`);

try {
  await send('Runtime.enable');
  await send('Page.navigate', {url: `http://${ip}:${port}/#${key}`});
  let up = false;
  for (let i = 0; i < 100 && !up; i++) { await pause(100); try { up = await page(`typeof link!=='undefined'&&link==='ws'&&!!st`); } catch {} }
  expect('page connects over the live channel', up);
  await page(`localStorage.setItem('lang','zh');lang='zh';applyLang()`);
  const S = await page('S');
  await settle();

  // 1. First tap pastes the text; the box keeps it.
  let at = logSize();
  await typeBox('今天天气不错');
  let v = await view();
  expect('a draft is not sent by itself', dryKeys(logSince(at)).length === 0 && v.line === '' && v.label === S.paste);
  await tap('paste');
  await settle();
  let keys = dryKeys(logSince(at));
  v = await view();
  expect('first tap pastes the text', keys.length === 1 && /^paste "今天天气不错" \| field="今天天气不错"$/.test(keys[0]), keys);
  expect('the box keeps the text, marked as on the computer', v.box === '今天天气不错' && v.line.startsWith(S.segOn) && v.label === S.paste && v.live && v.live.sid, JSON.stringify(v));

  // 2. Nothing changed: harmless.
  at = logSize();
  await tap('paste');
  await settle();
  v = await view();
  expect('tapping again with nothing changed sends nothing', dryKeys(logSince(at)).length === 0 && v.msg === S.upToDate, JSON.stringify(v));

  // 3. An edit in the box waits for the button, then only the difference is replayed.
  at = logSize();
  await typeBox('今天天气很好');
  await pause(400);
  v = await view();
  expect('an edit is not synced until the button is tapped', dryKeys(logSince(at)).length === 0 && v.label === S.update && v.line === S.segDirty && /dirty/.test(v.cls), JSON.stringify(v));
  await tap('paste');
  await settle();
  keys = dryKeys(logSince(at));
  v = await view();
  expect('update replays only the difference', keys.length === 1 && /^backspace x2, paste "很好" \| field="今天天气很好"$/.test(keys[0]), keys);
  expect('after the update the box is on the computer again', v.label === S.paste && v.line.startsWith(S.segOn) && v.sess === '今天天气很好', JSON.stringify(v));

  // 4. More dictation in the same box: an insert at the end.
  at = logSize();
  await typeBox('今天天气很好，出去走走');
  await tap('paste');
  await settle();
  keys = dryKeys(logSince(at));
  expect('more dictation is appended, not retyped', keys.length === 1 && /^paste "，出去走走" \| field="今天天气很好，出去走走"$/.test(keys[0]), keys);

  // 5. Clearing the box and tapping deletes the entry on the computer.
  at = logSize();
  await typeBox('');
  v = await view();
  expect('an emptied box can still be sent', v.label === S.update && !(await page(`el('paste').disabled`)), JSON.stringify(v));
  await tap('paste');
  await settle();
  keys = dryKeys(logSince(at));
  v = await view();
  expect('clear and send deletes the entry on the computer', keys.length === 1 && /^backspace x11 \| field=""$/.test(keys[0]) && v.line === S.segEmpty && !v.enterOff, keys.concat(JSON.stringify(v)));
  // Dictating again goes into the same, now empty, entry.
  at = logSize();
  await typeBox('重新说');
  await tap('paste');
  await settle();
  keys = dryKeys(logSince(at));
  expect('dictating after a delete continues the entry', keys.length === 1 && /^paste "重新说" \| field="重新说"$/.test(keys[0]), keys);

  // 6. Enter: pending changes first, then Return; the entry ends and the box empties.
  at = logSize();
  await typeBox('重新说一遍');
  expect('Enter is enabled with unsent changes', !(await page(`el('send').disabled`)));
  await tap('send');
  v = await view();
  expect('Enter empties the box at once', v.box === '' && v.line === '' && !v.live, JSON.stringify(v));
  await settle();
  keys = dryKeys(logSince(at));
  v = await view();
  expect('Enter syncs the change, then presses Return', keys.length === 2 && /^paste "一遍" \| field="重新说一遍"$/.test(keys[0]) && /^return x1/.test(keys[1]), keys);
  expect('the entry goes to history as sent', v.hist[0] && v.hist[0].text === '重新说一遍' && v.hist[0].reason === 'entered' && v.sess === null, JSON.stringify(v.hist));

  // 7. Enter with an empty box: a plain Return.
  at = logSize();
  await tap('send');
  await settle();
  keys = dryKeys(logSince(at));
  expect('Enter with an empty box presses Return only', keys.length === 1 && /^return x1/.test(keys[0]), keys);

  // 8. Enter with a draft that was never sent: pasted and Return in one go.
  at = logSize();
  await typeBox('一次发完');
  await tap('send');
  await settle();
  keys = dryKeys(logSince(at));
  expect('Enter with a new draft pastes it and presses Return', keys.length === 1 && /^paste "一次发完", return x1/.test(keys[0]), keys);

  // 9. The window changes while the box has unsent changes: the text stays as a new draft.
  await typeBox('hello');
  await tap('paste');
  await settle();
  await typeBox('hello world');
  win++; await front();
  await pause(300);
  v = await view();
  expect('switching windows keeps unsent text as a new draft', v.box === 'hello world' && !v.live && v.line === '' && v.label === S.paste && v.msg === S.keptDraft, JSON.stringify(v));
  expect('the ended entry is in history with what the computer had', v.hist[0] && v.hist[0].text === 'hello' && v.hist[0].reason === 'window', JSON.stringify(v.hist));
  at = logSize();
  await tap('paste');
  await settle();
  keys = dryKeys(logSince(at));
  expect('the kept draft is sent as a new entry', keys.length === 1 && /^paste "hello world" \| field="hello world"$/.test(keys[0]), keys);

  // 10. The window changes with nothing unsent: the entry ends and the box empties.
  win++; await front();
  await pause(300);
  v = await view();
  expect('switching windows with nothing unsent empties the box', v.box === '' && !v.live && v.hist[0].text === 'hello world', JSON.stringify(v));

  // 11. Quick phrases. A draft that was never sent is left alone.
  const phrase = (await page('phraseList()'))[0];
  expect('quick phrases are listed', typeof phrase === 'string' && phrase.length > 0);
  await typeBox('还没发的草稿');
  at = logSize();
  await page(`document.querySelector('#phrases .phrase').click()`);
  await settle();
  keys = dryKeys(logSince(at));
  v = await view();
  expect('a phrase leaves a never-sent draft untouched', v.box === '还没发的草稿' && !v.live && keys.length === 1 && keys[0].startsWith(`paste "${phrase}", return x1`), keys.concat(JSON.stringify(v)));
  // An entry that is on the computer ends first, so the phrase does not join it.
  await typeBox('已经发出的');
  await tap('paste');
  await settle();
  at = logSize();
  await page(`document.querySelector('#phrases .phrase').click()`);
  await settle();
  keys = dryKeys(logSince(at));
  v = await view();
  expect('a phrase ends the entry on the computer first', v.box === '' && !v.live && keys.length === 1 && keys[0].startsWith(`paste "${phrase}", return x1 | field="${phrase}"`), keys.concat(JSON.stringify(v)));
  expect('the entry and the phrase are separate in history', v.hist.some(h => h.text === '已经发出的' && h.reason === 'manual') && v.hist.some(h => h.text === phrase && h.reason === 'entered'), JSON.stringify(v.hist));

  // 12. End entry: the text stays on the computer, the box empties.
  await typeBox('留在电脑上');
  await tap('paste');
  await settle();
  at = logSize();
  await tap('endSession');
  await settle();
  v = await view();
  expect('End entry empties the box and presses nothing', v.box === '' && !v.live && v.sess === null && dryKeys(logSince(at)).length === 0 && v.hist[0].text === '留在电脑上' && v.hist[0].reason === 'manual', JSON.stringify(v));
  // End entry with unsent changes keeps them.
  await typeBox('第二段');
  await tap('paste');
  await settle();
  await typeBox('第二段改过');
  await tap('endSession');
  await settle();
  v = await view();
  expect('End entry keeps unsent changes as a new draft', v.box === '第二段改过' && !v.live && v.msg === S.keptDraft && v.hist[0].text === '第二段', JSON.stringify(v));

  // 13. Reuse from history puts the text back as a new unsent draft.
  await typeBox('');
  await page(`document.querySelector('#hist .entry .foot .link:last-child').click()`);
  v = await view();
  expect('Reuse puts history text into the box as a new draft', v.box === '第二段' && !v.live && v.line === '' && v.label === S.paste, JSON.stringify(v));
  await typeBox('');

  // 14. An entry that ends after 10 idle minutes is not emptied under the user's eyes (page logic, no waiting).
  await typeBox('放着不动');
  await tap('paste');
  await settle();
  await page(`endLive('idle')`);   // what the page does when the computer closes the entry after 10 idle minutes
  await call({a: 'new', id: id()});
  v = await view();
  expect('idle end keeps the text on screen, marked as ended', v.box === '放着不动' && !v.live && v.line === S.segHeld && /held/.test(v.cls) && !v.enterOff, JSON.stringify(v));
  await page(`box.dispatchEvent(new Event('pointerdown'))`);
  v = await view();
  expect('touching the box then empties it', v.box === '' && v.line === '', JSON.stringify(v));

  // 15. A reload brings back the entry in the box.
  await typeBox('刷新以后还在');
  await tap('paste');
  await settle();
  await typeBox('刷新以后还在吗');
  await send('Page.reload');
  up = false;
  for (let i = 0; i < 100 && !up; i++) { await pause(100); try { up = await page(`typeof link!=='undefined'&&link==='ws'&&!!st`); } catch {} }
  await pause(300);
  v = await view();
  expect('after a reload the box and its entry are restored', v.box === '刷新以后还在吗' && v.live && v.live.text === '刷新以后还在' && v.line === S.segDirty, JSON.stringify(v));
  await page(`el('endSession').click()`);
  await settle();
  await typeBox('');

  // 16. No auto-paste possible (no Accessibility, or the screen is locked): copied only, the box empties.
  await front({trusted: false});
  at = logSize();
  await typeBox('只能复制');
  await tap('paste');
  await settle();
  v = await view();
  expect('without auto-paste the text is copied and goes to history', v.box === '' && !v.live && v.msg === S.no_ax && v.hist[0].text === '只能复制' && v.hist[0].reason === 'copied' && /DRY clipboard only: "只能复制"/.test(logSince(at)), JSON.stringify(v));
  await front({trusted: true});

  // VoiceBridge's own window in front: the page keeps the text, says why, and Enter stays enabled.
  await front({pid: 4300, name: 'VoiceBridge', bid: 'io.github.diegoyleowu.VoiceBridge'});
  await pause(300);
  at = logSize();
  await typeBox('别输到自己');
  await tap('paste');
  await settle();
  v = await view();
  expect('own window in front: the text stays as a draft with a clear note', v.box === '别输到自己' && !v.live && v.msg === S.self_front && !v.enterOff, JSON.stringify(v));
  await tap('send');
  await settle();
  v = await view();
  expect('own window in front: Enter is refused and the draft comes back', v.box === '别输到自己' && v.msg.startsWith(S.self_front) && dryKeys(logSince(at)).length === 0 && !/clipboard only/.test(logSince(at)), JSON.stringify(v));
  await typeBox('');
  await front({pid: 4242, name: 'DryRunApp', bid: 'test.dryrun.app'});
  await pause(300);

  // 17. Offline: taps are kept as one pending update, and only the difference lands once connected.
  const offline = () => page(`(()=>{retryTimer=1;const s=ws;ws=null;s.dropped=1;s.close();down('page_test')})()`);
  const online = () => page(`(()=>{retryTimer=0;attempts=0;openSocket()})()`);
  await typeBox('离线也能改');
  await tap('paste');
  await settle();
  await offline();
  at = logSize();
  await typeBox('离线也能改字');
  await tap('paste');
  await typeBox('离线也能改好字');
  await tap('paste');
  v = await view();
  const pending = await page(`Q.filter(o=>o.a==='edit').map(o=>o.text)`);
  expect('offline taps leave one pending update with the latest text', pending.length === 1 && pending[0] === '离线也能改好字' && v.line === S.segWaiting, JSON.stringify([pending, v]));
  await online();
  await pause(500);
  await settle();
  keys = dryKeys(logSince(at));
  expect('once connected only the difference is replayed', keys.length === 1 && /^paste "好字" \| field="离线也能改好字"$/.test(keys[0]), keys);

  // 18. An Enter that cannot be delivered in time gives the entry back, still linked to the computer.
  await offline();
  at = logSize();
  await typeBox('离线也能改好字了');
  await tap('send');
  await page(`for(const o of Q)o.ts-=16000;expireEnters()`);
  v = await view();
  expect('an expired Enter puts the entry back in the box', v.box === '离线也能改好字了' && v.live && v.live.text === '离线也能改好字' && v.line === S.segDirty && v.msg === S.enterDroppedText, JSON.stringify(v));
  await online();
  await pause(500);
  await settle();
  expect('nothing was sent for the expired Enter', dryKeys(logSince(at)).length === 0, dryKeys(logSince(at)));
  await page(`el('endSession').click()`);
  await settle();
  await typeBox('');

  // 19. Public access: the page as the tunnel serves it, at http://vb.test/ with no port.
  if (!hasPublic) console.log('skip public mode (start the instance with --public-host vb.test)');
  else {
    await send('Network.enable');
    const connected = async () => { for (let i = 0; i < 100; i++) { await pause(100); try { if (await page(`typeof link!=='undefined'&&link==='ws'&&!!st`)) return true; } catch {} } return false; };
    requests.length = 0;
    await send('Page.navigate', {url: `http://vb.test/#${key}`});
    expect('public mode: connects over the live channel on /ws', await connected() && await page('PUBLIC&&WS_URL') === 'ws://vb.test/ws');
    // A phone that once finished the https setup would probe port+2: never over the tunnel.
    await page(`localStorage.setItem('preferHttps','1')`);
    await send('Page.reload');
    up = await connected();
    await pause(1600);
    expect('public mode: no https probe, no /pair, no /known', up && !requests.some(u => /\/(pair|known)$/.test(u) || u.includes(':' + (+port + 2)) || u.startsWith('https:')), requests);
    at = logSize();
    await typeBox('外网也能输入');
    await tap('paste');
    await settle();
    keys = dryKeys(logSince(at));
    expect('public mode: text reaches the computer', keys.length === 1 && /^paste "外网也能输入"/.test(keys[0]) && /via=public/.test(logSince(0).slice(-20000)), keys);
    await page(`el('endSession').click()`);
    await settle();
    await typeBox('');
    expect('public mode: no http/https switch in settings', await page(`(openSettings(true),el('secBtn').closest('.item').hidden&&el('repairBtn').hidden)`));
    await page('openSettings(false)');
    // No key: the page asks for the QR code and offers no code entry, and asks the computer nothing.
    await page(`localStorage.removeItem('key')`);
    requests.length = 0;
    await send('Page.reload');
    await pause(2500);
    v = await page(`({pair:!el('pairView').hidden,code:el('code').hidden,go:el('pairGo').hidden,lead:document.querySelector('#pairView .lead').textContent,want:S.pairLeadPublic})`);
    expect('public mode without a key: scan the QR code, no code entry', v.pair && v.code && v.go && v.lead === v.want, JSON.stringify(v));
    expect('public mode without a key: never asks /known or /pair', !requests.some(u => /\/(pair|known)$/.test(u)), requests);
  }
} catch (e) {
  expect('page test ran without errors', false, e.stack || e.message);
}
await front({win: 1});
await call({a: 'new', id: id()});
console.log(`${passed} passed, ${failed} failed`);
quit(failed ? 1 : 0);
