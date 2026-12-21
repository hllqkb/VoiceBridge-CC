// Process test for the single-instance guard against a running dry-run instance.
// A second copy on the same port must exit without serving; a copy on another port may run.
// Run: node mac/tests/single.mjs <lan-ip>:<port>
import { execSync, spawn } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
const [host, portText] = (process.argv[2] || '').split(':'), port = +portText;
const key = execSync('defaults read io.github.diegoyleowu.VoiceBridge pair-dryrun').toString().trim();
const logFile = process.env.VB_LOG || homedir() + '/Library/Logs/VoiceBridge-dryrun.log';   // VB_LOG: an instance started with --log
let pass = 0, fail = 0;
const ok = (name, cond, extra = '') => { cond ? pass++ : fail++; console.log((cond ? 'ok   ' : 'FAIL ') + name + (cond ? '' : ' ' + JSON.stringify(extra))); };
const sleep = ms => new Promise(r => setTimeout(r, ms));
const sh = c => { try { return execSync(c, { stdio: ['ignore', 'pipe', 'ignore'] }).toString().trim(); } catch { return ''; } };
const pids = p => sh(`pgrep -f '[V]oiceBridge.*--dryrun.*--port ${p}'`).split('\n').filter(Boolean);
const listeners = p => [...new Set(sh(`lsof -nP -iTCP:${p} -sTCP:LISTEN -t`).split('\n').filter(Boolean))];
const boot = async () => (await (await fetch(`http://${host}:${port}/api`, { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Pair': key }, body: JSON.stringify({ action: 'status' }) })).json()).st.boot;
// Starts another copy and reports how it ended (or that it is still running after `ms`).
function launch(args, ms) {
  return new Promise(res => {
    const t0 = Date.now(), c = spawn(binary, args, { stdio: 'ignore' });
    const timer = setTimeout(() => res({ running: true, child: c }), ms);
    c.on('exit', code => { clearTimeout(timer); res({ running: false, code, ms: Date.now() - t0 }); });
  });
}
const first = pids(port);
ok('one dry-run instance to start with', first.length === 1, first);
const binary = sh(`ps -o comm= -p ${first[0]}`);
const firstBoot = await boot();
const realBefore = sh("pgrep -f '[/]Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge'");
let at = readFileSync(logFile, 'utf8').length;

let r = await launch(['--dryrun', '--port', String(port), '--quiet'], 4000);
ok('second copy on the same port exits by itself, status 0', r.running === false && r.code === 0, r);
ok('it gives up quickly', r.ms < 2500, r);
let log = readFileSync(logFile, 'utf8').slice(at);
ok('refusal is logged with the pid of the running copy', new RegExp(`second launch refused: VoiceBridge is already running \\(pid ${first[0]}\\)`).test(log), log);
ok('the second copy never started serving', !/ launch version=|listener ready/.test(log), log);
ok('first copy still running, same launch', pids(port).join() === first.join() && await boot() === firstBoot);
ok('exactly one process listens on the http port', listeners(port).join() === first.join(), listeners(port));
ok('exactly one process listens on the ws port', listeners(port + 1).join() === first.join(), listeners(port + 1));

at = readFileSync(logFile, 'utf8').length;
r = await launch(['--dryrun', '--port', String(port)], 4000);
await sleep(300);
log = readFileSync(logFile, 'utf8').slice(at);
ok('without --quiet the second copy asks the first to show its window', r.running === false && /exits after asking it to show its window/.test(log) && /show window requested by a second launch/.test(log), log);

at = readFileSync(logFile, 'utf8').length;
r = await launch(['--dryrun', '--port', String(port), '--quiet', '--after-restart'], 2500);
ok('after-restart marker: keeps waiting for the lock instead of giving up at once', r.running === true);
r.child.kill(); await sleep(300);
ok('a waiting copy binds nothing', listeners(port).join() === first.join() && !/listener ready/.test(readFileSync(logFile, 'utf8').slice(at)));

const other = port + 20;
r = await launch(['--dryrun', '--port', String(other), '--quiet'], 2500);
ok('a dry-run on another port has its own lock and runs', r.running === true && listeners(other).length === 1, listeners(other));
r.child.kill(); await sleep(500);
ok('and is gone after the test', pids(other).length === 0);
ok('the real app was not touched', sh("pgrep -f '[/]Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge'") === realBefore);
console.log(`${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
