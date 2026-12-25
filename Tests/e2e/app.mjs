#!/usr/bin/env node
// Runs the real app with simulated lamps and checks it from both sides: the command line and HomeKit.
//   node Tests/e2e/app.mjs [path to the TankLight executable]
// Every scenario has its own app, folder and port, so they run at the same time.
import { execFile, spawn } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { Connection, Controller, pairings } from './controller.mjs';

const executable = path.resolve(process.argv[2] ?? '.build/debug/TankLight');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const [a, b] = ['02:00:00:00:00:01', '02:00:00:00:00:02'];
let failures = 0, passed = 0;

class App {
  /** A `*` after a model name means that the lamp was switched on just now. */
  constructor(scenario, models) {
    this.scenario = scenario;
    this.home = mkdtempSync('/tmp/tl-');            // socket paths must be short
    this.env = { ...process.env, TANKLIGHT_HOME: this.home, TANKLIGHT_SIMULATE: models, TANKLIGHT_HEADLESS: '1' };
  }
  check(what, actual, expected) {
    const ok = JSON.stringify(actual) === JSON.stringify(expected);
    if (ok) passed++; else failures++;
    console.log(`${ok ? 'ok  ' : 'FAIL'} [${this.scenario}] ${what}${ok ? '' : `\n       got      ${JSON.stringify(actual)}\n       expected ${JSON.stringify(expected)}`}`);
  }
  async until(what, probe, ms = 6000) {
    for (const end = Date.now() + ms; Date.now() < end; await sleep(100)) if (await probe()) return this.check(what, true, true);
    this.check(what, false, true);
  }
  async launch() {
    this.process = spawn(executable, [], { env: this.env, stdio: 'inherit' });
    for (let i = 0; i < 50 && !existsSync(path.join(this.home, 'control.sock')); i++) await sleep(100);
    for (let i = 0; i < 50 && (await this.cli('status')).homeKit?.network !== 'visible'; i++) await sleep(100);
  }
  async quit() {
    await this.cli('quit');
    if (this.process.exitCode === null) await new Promise((r) => this.process.once('exit', r));
  }
  cli(...args) {
    return new Promise((resolve) => execFile(executable, args, { env: this.env }, (error, stdout, stderr) => {
      this.progress = stderr;
      try { resolve(JSON.parse(stdout)); } catch { resolve({ ok: false, error: `unreadable: ${stdout}${stderr}` }); }
    }));
  }
  simulate(...args) { return this.cli('simulate', ...args.map(String)); }
  async lamp(index) { return (await this.cli('status')).lamps[index]; }
  async shows(number, levels) { return JSON.stringify((await this.simulate('show', number)).levels) === JSON.stringify(levels); }
  async connected() { return (await this.cli('status')).lamps.every((x) => x.connection === 'connected'); }
  saved() { return JSON.parse(readFileSync(path.join(this.home, 'state.json'))); }

  async pair() {
    const phone = new Controller();
    this.check('pairs', await phone.pair(new Connection(this.saved().homeKit.port), (await this.cli('pair')).setupCode), 'paired');
    return phone;
  }
  /** A verified connection with shortcuts for reading, writing and events. */
  async session(phone) {
    const c = await phone.connect(this.saved().homeKit.port);
    c.put = async (entries) => (await c.json('PUT', '/characteristics', { characteristics: entries.map(([aid, iid, value]) => ({ aid, iid, value })) })).status;
    c.get = async (ids) => { const r = await c.json('GET', `/characteristics?id=${ids}`); return [r.status, r.body.characteristics.map((x) => x.value ?? x.status)]; };
    c.subscribe = (aids) => c.json('PUT', '/characteristics', { characteristics: aids.flatMap((aid) => [11, 12].map((iid) => ({ aid, iid, ev: true }))) });
    c.news = async () => { await sleep(600); return c.events.splice(0).map((e) => [e.aid, e.iid, e.value]).sort(); };
    return c;
  }
}

async function adding(app) {
  await app.launch();
  const first = await app.cli('status');
  app.check('starts without lamps', [first.ok, first.bluetooth, first.lamps, first.homeKit.paired], [true, 'ready', [], false]);
  app.check('says what to do first', first.nextStep.startsWith("Run 'scan'"), true);
  const mode = (file) => (statSync(path.join(app.home, file)).mode & 0o777).toString(8);
  app.check('only the user can read the state', [mode('.'), mode('state.json')], ['700', '600']);
  const scan = await app.cli('scan', '2');
  app.check('finds lamps', scan.nearby.map((x) => [x.id, x.model, x.support, x.readyToAdd]).sort(), [
    [a, 'NL-5S-530-S41', 'supported', false], [b, 'NL-6S-6140-P32', 'supported', false],
    ['02:00:00:00:00:03', 'N530S-AT5-Z03', 'older generation, not supported', false],
    ['02:00:00:00:00:04', 'XX-1', 'unknown model', false]]);
  const error = async (...args) => (await app.cli('add', ...args)).error;
  app.check('refuses what it cannot control', await Promise.all([error('02:00:00:00:00:03', '--wait', '2'), error('02:00:00:00:00:04', '--wait', '2'), error('AA:AA:AA:AA:AA:AA', '--wait', '1'), error(a, '--wait', '1')]), [
    'this lamp model is not supported', 'this lamp model is not supported',
    'the lamp was not found', 'the lamp was not switched off and on in time']);
  const waiting = app.cli('add', a, '--name', '小缸', '--wait', '20');
  await sleep(1000); await app.simulate('power-cycle', 1);
  const added = await waiting;
  app.check('adds a lamp that had another owner', [added.ok, added.lamp?.name, added.lamp?.model], [true, '小缸', 'NL-5S-530-S41']);
  app.check('told the user what to do', app.progress.includes('unplug it'), true);
  app.check('starts with the factory colours', [added.lamp?.preset, added.lamp?.brightness, added.lamp?.on], ['AT5/正白', 90, true]);
  await app.until('stays connected', () => app.connected());
  app.check('adds a lamp again that is connected already', (await app.cli('add', a, '--wait', '1')).ok, true);
  const lamps = (await app.cli('status')).lamps;
  app.check('adding it twice keeps name and accessory', [lamps.map((x) => x.name), app.saved().lamps.map((x) => x.accessoryID)], [['小缸'], [2]]);
  await app.until('is connected afterwards', () => app.connected());
  app.check('next is pairing', (await app.cli('status')).nextStep.startsWith("Run 'pair'"), true);
  app.check('unknown command', (await app.cli('nonsense')).ok, false);
  await app.simulate('take-over', 1);
  await app.until('notices that another app took the lamp', async () => (await app.lamp(0)).connection === 'refused');
  app.check('and how to get it back', (await app.cli('set', '小缸', 'on')).ok || (await app.cli('status')).nextStep, "小缸 was taken over by another app. Run 'add 02:00:00:00:00:01' to take it back.");
}

async function control(app) {
  await app.launch();
  await app.cli('add', a, '--name', '小缸'); await app.cli('add', b, '--name', '大缸 🐟');
  const { setupCode, setupURI } = await app.cli('pair');
  app.check('setup code and QR text', [/^\d{3}-\d{2}-\d{3}$/.test(setupCode), /^X-HM:\/\/[0-9A-Z]{13}$/.test(setupURI)], [true, true]);
  const p = await app.session(await app.pair());
  const { body: { accessories } } = await p.json('GET', '/accessories');
  const names = accessories.map((x) => x.services[0].characteristics.find((y) => y.type === '23').value);
  app.check('shows both lamps', [accessories.map((x) => x.aid), names.slice(1)], [[1, 2, 3], ['小缸', '大缸']]);
  await p.subscribe([2, 3]);

  app.check('HomeKit switches off', await p.put([[2, 11, false]]), 204);
  await app.until('the lamp is off', async () => !(await app.simulate('show', 1)).on);
  app.check('the command line sees it', (await app.lamp(0)).on, false);
  app.check('HomeKit sets power and brightness', await p.put([[2, 11, true], [2, 12, 100]]), 204);
  await app.until('the lamp gets the official mix', () => app.shows(1, [111, 91, 126, 63, 0]));
  app.check('no echo to the sender', await p.news(), []);
  app.check('command line dims', (await app.cli('set', '小缸', '30')).lamps?.[0].brightness, 30);
  app.check('HomeKit is told', await p.news(), [[2, 12, 30]]);
  app.check('HomeKit reads it', await p.get('2.11,2.12'), [200, [true, 30]]);
  await app.cli('set', b, '100');
  await app.until('the fan follows the brightness', () => app.shows(2, [83, 91, 161, 90, 145]));
  await app.cli('preset', b, '自然/自然');
  await app.until('a preset changes the mix', () => app.shows(2, [62, 150, 134, 75, 145]));
  await p.news();
  await app.simulate('off', 2);
  app.check('a change at the lamp reaches HomeKit', await p.news(), [[3, 11, false]]);
  app.check('and the command line', (await app.lamp(1)).on, false);
}

async function trouble(app) {
  await app.launch();
  await app.cli('add', a, '--name', '小缸');
  const phone = await app.pair();
  let p = await app.session(phone);
  await app.simulate('lose', 1, 2);
  await p.put([[2, 11, true], [2, 12, 77]]);
  await app.until('lost messages are sent again', () => app.shows(1, [85, 67, 93, 51, 0]));
  await app.simulate('wrong-password', 1);
  await p.put([[2, 12, 70]]);
  await app.until('another program with a wrong password does no harm', () => app.shows(1, [78, 60, 87, 48, 0]));
  await app.simulate('disconnect', 1);
  app.check('a short interruption stays hidden', [await p.put([[2, 12, 60]]), (await p.get('2.12'))[0]], [204, 200]);
  await app.until('the command arrives after reconnecting', () => app.shows(1, [68, 55, 79, 43, 0]));
  await app.simulate('power-cycle', 1);
  await sleep(500);
  app.check('notices a power cut', (await app.lamp(0)).connection, 'searching');
  await app.until('and reconnects as soon as the lamp is back', () => app.connected(), 3000);

  await sleep(1200);
  const before = JSON.stringify(app.saved());
  await app.quit(); await app.launch();
  p = await app.session(phone);
  app.check('a phone reconnects after a restart', await p.get('2.11,2.12'), [200, [true, 60]]);
  await app.until('and so does the lamp', () => app.connected());
  app.check('nothing was forgotten', JSON.stringify(app.saved()) === before, true);
}

async function sharing(app) {
  await app.launch();
  await app.cli('add', a); await app.cli('add', b);
  const names = (await app.cli('status')).lamps.map((x) => x.name);      // in the language of this Mac
  app.check('default names differ', names, [names[0], `${names[0]} 2`]);
  const p = await app.session(await app.pair()), hub = new Controller();
  app.check('share with a hub', await pairings.add(p, hub, true), 'ok');
  await app.session(hub);
  app.check('status counts devices', (await app.cli('status')).homeKit, { connectedDevices: 2, network: 'visible', paired: true, pairedDevices: 2 });
  const config = app.saved().homeKit.configNumber;
  app.check('remove a lamp', (await app.cli('remove', b)).ok, true);
  await sleep(200);
  app.check('HomeKit learns about it', [app.saved().homeKit.configNumber, (await p.get('3.11'))[0]], [config + 1, 207]);
  await app.cli('add', b);
  app.check('a new accessory id for a lamp added again', app.saved().lamps.map((x) => x.accessoryID), [2, 4]);
  app.check('unpair needs a yes', (await app.cli('unpair')).ok, false);
  app.check('unpair', [(await app.cli('unpair', '--yes')).ok, (await app.cli('status')).homeKit.paired], [true, false]);
  await Promise.race([p.closing, sleep(2000)]);
  app.check('phones are disconnected', p.closed, true);
}

async function protocol(app) {
  await app.launch();
  await app.cli('add', a);
  const { setupCode } = await app.cli('pair');
  const script = fileURLToPath(new URL('homekit.mjs', import.meta.url));
  const output = await new Promise((resolve) => execFile(process.execPath, [script, app.saved().homeKit.port, setupCode], (_, stdout) => resolve(stdout)));
  const expected = readFileSync(new URL('homekit.expected.txt', import.meta.url), 'utf8').trim().split('\n');
  const steps = output.trim().split('\n');
  expected.forEach((line, i) => app.check(line.slice(0, 46).trim(), steps[i], line));
  app.check('no more steps than that', steps.length, expected.length);
}

const apps = [];
setTimeout(() => { console.log('FAIL took longer than a minute'); apps.forEach((x) => x.process?.kill()); process.exit(1); }, 60_000);
const fresh = 'NL-5S-530-S41*,NL-6S-6140-P32*';
await Promise.all([
  [adding, 'NL-5S-530-S41,NL-6S-6140-P32,N530S-AT5-Z03,XX-1'], [control, fresh], [trouble, fresh], [sharing, fresh],
  [protocol, 'NL-5S-530-S41*'],
].map(async ([scenario, models]) => {
  const app = new App(scenario.name, models);
  apps.push(app);
  try {
    await scenario(app);
  } catch (error) {
    failures++;
    console.log(`FAIL [${scenario.name}]`, error);
  } finally {
    app.process?.kill();
    rmSync(app.home, { recursive: true, force: true });
  }
}));
console.log(failures ? `${failures} failed, ${passed} passed` : `all ${passed} passed`);
process.exit(failures ? 1 : 0);
