// Protocol tests for the window switcher against a running dry-run instance.
// The dry-run instance lists stand-in apps and never changes the real focus.
// Run: node mac/tests/switcher.mjs <lan-ip>:<port>
import { execSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
const [host, portText] = (process.argv[2] || '').split(':'), port = +portText;
const key = execSync('defaults read io.github.diegoyleowu.VoiceBridge pair-dryrun').toString().trim();
const logFile = process.env.VB_LOG || homedir() + '/Library/Logs/VoiceBridge-dryrun.log';   // VB_LOG: an instance started with --log
let pass = 0, fail = 0;
const ok = (name, cond, extra = '') => { cond ? pass++ : fail++; console.log((cond ? 'ok   ' : 'FAIL ') + name + (cond ? '' : ' ' + JSON.stringify(extra))); };
const sleep = ms => new Promise(r => setTimeout(r, ms));
function open() {
  return new Promise((res, rej) => {
    const ws = new WebSocket(`ws://${host}:${port + 1}/`);
    const waiting = new Map(); let n = 0; ws.pushes = [];
    ws.onmessage = e => { const m = JSON.parse(e.data); if (m.re != null) { waiting.get(m.re)?.(m); waiting.delete(m.re); } else ws.pushes.push(m); };
    ws.req = m => new Promise(r => { const k = ++n; waiting.set(k, r); ws.send(JSON.stringify({ ...m, n: k })); });
    ws.onopen = () => res(ws); ws.onerror = () => rej(new Error('ws error'));
  });
}
let id = 0; const nid = () => 'sw' + Date.now() + '-' + (++id);
const SECRET = 'private-title-' + Date.now();
const targets = [
  { pid: 4242, name: 'DryRunApp', bid: 'test.dryrun.app', windows: [{ title: 'main.swift' }, { title: SECRET, min: true }] },
  { pid: 5001, name: 'Slack', bid: 'com.tinyspeck.slackmacgap', windows: [{ title: 'general' }] },
  { pid: 6001, name: 'iTerm2', bid: 'com.googlecode.iterm2', windows: [{ title: 'claude' }, { title: 'logs' }] },
  { pid: 7001, name: 'VoiceBridge', bid: 'io.github.diegoyleowu.VoiceBridge', windows: [{ title: 'VoiceBridge' }] },
];
const raw = 'current\tS-2\n101\t1\tS-1\tclaude: search rank\n101\t2\tS-2\tclaude: voicebridge\n101\t2\tS-3\ttail -f log\n102\t1\tS-4\tzsh\n';

const unauth = await open();
let r = await unauth.req({ a: 'targets' });
ok('listing needs the pairing key', r.code === 'rescan' && !r.apps, r);
const ws = await open(); await ws.req({ a: 'hello', key });
await ws.req({ a: 'debug', pid: 4242, name: 'DryRunApp', bid: 'test.dryrun.app', win: 100, trusted: true, targets, iterm: 'ok', itermRaw: raw });
await ws.req({ a: 'new', id: nid() });

r = await ws.req({ a: 'targets' });
ok('lists apps with the current one marked, never VoiceBridge itself', r.ok && r.ax === true && r.apps.map(a => a.name).join() === 'DryRunApp,Slack,iTerm2' && r.apps[0].front && !r.apps[1].front, r);
const dry = r.apps[0], slack = r.apps[1], iterm = r.apps[2];
ok('windows by title, minimized flagged, current marked', dry.windows.length === 2 && dry.windows[0].title === 'main.swift' && dry.windows[0].cur === true && dry.windows[1].min === true && dry.windows[1].cur === false, dry.windows);
ok('iTerm2 sessions with window, tab and pane', iterm.iterm === 'ok' && iterm.sessions.length === 4 && iterm.sessions[2].name === 'tail -f log' && iterm.sessions[2].win === 1 && iterm.sessions[2].tab === 2 && iterm.sessions[2].pane === 2 && iterm.sessions[2].panes === 2, iterm.sessions);
ok('iTerm2 current session is not marked while another app is in front', iterm.sessions.every(x => !x.cur));

// switching closes the open entry and updates the front app at once
r = await ws.req({ a: 'paste', id: nid(), text: 'draft in DryRunApp' });
const sid = r.st.sess.sid;
ws.pushes.length = 0;
r = await ws.req({ a: 'switch', id: nid(), target: slack.id });
ok('switch to an app', r.ok && r.code === 'switched' && r.arg === 'Slack' && r.st.front === 'Slack', r);
ok('open entry closed by the switch', !r.st.sess && r.hist.some(h => h.sid === sid && h.reason === 'switched'), r.hist);
await sleep(150);
ok('state pushed to phones', ws.pushes.some(p => p.ev === 'st' && p.st.front === 'Slack'));
const swId = nid();
r = await ws.req({ a: 'switch', id: swId, target: dry.windows[1].id });
ok('switch to a minimized window of another app', r.ok && r.st.front === 'DryRunApp', r);
r = await ws.req({ a: 'targets' });
ok('that window is now the current one', r.apps[0].windows[1].cur === true && r.apps[0].windows[0].cur === false, r.apps[0].windows);
r = await ws.req({ a: 'switch', id: swId, target: dry.windows[1].id });
ok('retry with the same id answers from the saved reply', r.ok && r.code === 'switched');
r = await ws.req({ a: 'paste', id: nid(), text: 'x' }); const sid2 = r.st.sess.sid;
r = await ws.req({ a: 'switch', id: nid(), target: dry.windows[0].id });
ok('other window of the same app also closes the entry', r.ok && !r.st.sess && r.hist.some(h => h.sid === sid2), r.st);
r = await ws.req({ a: 'switch', id: nid(), target: iterm.sessions[2].id });
ok('switch to an iTerm2 pane', r.ok && r.arg === 'iTerm2' && r.st.front === 'iTerm2', r);
r = await ws.req({ a: 'targets' });
ok('that pane is now current', r.apps[2].sessions.filter(x => x.cur).map(x => x.name).join() === 'tail -f log', r.apps[2].sessions);

// stale and invalid targets
await ws.req({ a: 'debug', targets: [{ ...targets[0], windows: [{ title: SECRET, min: true }, { title: 'main.swift' }] }, targets[1], targets[2]] });
r = await ws.req({ a: 'switch', id: nid(), target: dry.windows[0].id });
ok('reordered windows: found again by title', r.ok && r.code === 'switched', r);
await ws.req({ a: 'debug', targets: [{ ...targets[0], windows: [{ title: 'other' }] }, targets[1], targets[2]] });
r = await ws.req({ a: 'switch', id: nid(), target: dry.windows[0].id });
ok('closed window -> switch_stale, focus unchanged', r.code === 'switch_stale' && !r.ok && r.st.front === 'DryRunApp', r);
r = await ws.req({ a: 'switch', id: nid(), target: 'a:9999' });
ok('unknown app -> switch_gone', r.code === 'switch_gone', r);
r = await ws.req({ a: 'switch', id: nid(), target: 's:NOPE-1' });
ok('unknown session -> switch_stale', r.code === 'switch_stale', r);
for (const bad of ['', 'w:1:0', 's:x" & (do shell script "id") & "', 'a:abc']) {
  r = await ws.req({ a: 'switch', id: nid(), target: bad });
  ok('invalid target rejected: ' + JSON.stringify(bad).slice(0, 14), r.code === 'invalid', r);
}
// iTerm2 permission states
await ws.req({ a: 'debug', targets, iterm: 'ask' });
r = await ws.req({ a: 'targets' });
ok('permission not asked yet: windows only, state ask', r.apps[2].iterm === 'ask' && r.apps[2].sessions.length === 0 && r.apps[2].windows.length === 2, r.apps[2]);
await ws.req({ a: 'debug', iterm: 'denied' });
r = await ws.req({ a: 'targets' });
ok('permission denied: windows only, state denied', r.apps[2].iterm === 'denied' && r.apps[2].sessions.length === 0);
r = await ws.req({ a: 'switch', id: nid(), target: 's:S-1' });
ok('session switch while denied -> switch_denied', r.code === 'switch_denied', r);
r = await ws.req({ a: 'switch', id: nid(), target: iterm.windows[1].id });
ok('window level still works for iTerm2', r.ok && r.st.front === 'iTerm2', r);
await ws.req({ a: 'debug', trusted: false });
r = await ws.req({ a: 'targets' });
ok('listing reports missing Accessibility', r.ax === false);
await ws.req({ a: 'debug', trusted: true, iterm: 'ok', pid: 4242, name: 'DryRunApp', bid: 'test.dryrun.app', win: 1 });
await sleep(200);
const log = readFileSync(logFile, 'utf8');
ok('log has switch lines with app name and hash', /switch kind=window id=#[0-9a-f]{6}[^\n]* app=DryRunApp -> switched/.test(log) && /switch kind=session id=#[0-9a-f]{6} app=iTerm2 -> switched/.test(log));
ok('window titles and session names never reach the log', !log.includes(SECRET) && !log.includes('tail -f log') && !log.includes('claude: voicebridge'));
console.log(`${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
