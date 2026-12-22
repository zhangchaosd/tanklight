#!/usr/bin/env node
// Drives a HomeKit bridge through everything a phone does and prints one line per step.
//   node homekit.mjs <port> <setup code> [--no-slices]
// The output has no random parts: app.mjs compares it with homekit.expected.txt, and two bridges can
// be compared with `diff`. hap-nodejs drops the connection when a frame arrives in tiny pieces; use
// --no-slices to compare the rest with it.
import { Connection, Controller, pairings } from './controller.mjs';

const port = Number(process.argv[2]), code = process.argv[3];
const wrongCode = code === '031-45-154' ? '031-45-155' : '031-45-154';
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const report = (step, result) => console.log(step.padEnd(46), typeof result === 'string' ? result : JSON.stringify(result));
const open = [];
const connect = (...args) => { const c = new Connection(port, ...args); open.push(c); return c; };

const phone = new Controller(), hub = new Controller(), stranger = new Controller();

// Before pairing
let c = connect();
report('identify while unpaired', (await c.json('POST', '/identify')).status);
report('accessories without encryption', (await c.json('GET', '/accessories')).status);
report('pair with a wrong code', await phone.pair(c, wrongCode));
report('verify before pairing', await phone.verify(connect()));
report('pair with the right code', await phone.pair(connect(), code));
report('pair a second time', await stranger.pair(connect(), code));
report('identify while paired', (await connect().json('POST', '/identify')).status);
report('verify as a stranger', await stranger.verify(connect()));

// The accessory database
const a = connect();
report('verify', await phone.verify(a));
const { body: { accessories } } = await a.json('GET', '/accessories');
const lamp = accessories.find((x) => x.services.some((s) => s.type === '43'));
const light = lamp.services.find((s) => s.type === '43');
const find = (type) => light.characteristics.find((x) => x.type === type);
const shape = ({ iid, value, ...rest }) => Object.fromEntries(Object.entries(rest).sort());
report('accessory ids', accessories.map((x) => x.aid));
report('On', shape(find('25')));
report('Brightness', shape(find('8')));
const info = lamp.services.find((s) => s.type === '3E');
report('information service', [info.iid, ...info.characteristics.map((x) => x.type).filter((t) => ['14', '20', '21', '23', '30', '52'].includes(t)).sort()]);
report('unique instance ids', accessories.every((x) => { const ids = x.services.flatMap((s) => [s.iid, ...s.characteristics.map((y) => y.iid)]); return new Set(ids).size === ids.length; }));

// Reading and writing
const on = { aid: lamp.aid, iid: find('25').iid }, brightness = { aid: lamp.aid, iid: find('8').iid };
const model = { aid: lamp.aid, iid: info.characteristics.find((x) => x.type === '21').iid };
const id = (...list) => list.map((x) => `${x.aid}.${x.iid}`).join(',');
const values = (reply) => [reply.status, (reply.body?.characteristics ?? []).map(({ aid, iid, ...rest }) => rest)];
const read = async (conn, ...list) => values(await conn.json('GET', `/characteristics?id=${id(...list)}`));
const put = async (conn, ...entries) => values(await conn.json('PUT', '/characteristics', { characteristics: entries }));

report('turn on at 60 %', await put(a, { ...on, value: true }, { ...brightness, value: 60 }));
report('read both', await read(a, on, brightness));
report('read with metadata', values(await a.json('GET', `/characteristics?id=${id(brightness)}&meta=1&perms=1&type=1&ev=1`)));
report('write 1 instead of true', [await put(a, { ...on, value: 0 }), await put(a, { ...on, value: 1 }), await read(a, on)]);
report('write to a read-only characteristic', await put(a, { ...model, value: 'x' }));
report('write to an unknown characteristic', await put(a, { aid: lamp.aid, iid: 9999, value: true }));
report('read an unknown accessory', await read(a, { aid: 999, iid: 1 }));
report('read without ids', (await a.json('GET', '/characteristics')).status);
report('write with response', await put(a, { ...brightness, value: 61, r: true }));
if (!process.argv.includes('--no-slices')) report('request in single bytes', values(await a.json('PUT', '/characteristics', { characteristics: [{ ...brightness, value: 62 }] }, 1)));
report('request of several frames', values(await a.json('PUT', '/characteristics', { padding: 'x'.repeat(5000), characteristics: [{ ...brightness, value: 63 }] })));
report('two requests at once', (await Promise.all([read(a, brightness), read(a, on)])));
report('unknown path', (await a.json('GET', '/nothing')).status);

// Timed writes
report('prepare', (await a.json('PUT', '/prepare', { ttl: 2500, pid: 42 })).body);
report('timed write', values(await a.json('PUT', '/characteristics', { pid: 42, characteristics: [{ ...brightness, value: 64 }] })));

// Events
report('subscribe', await put(a, { ...on, ev: true }, { ...brightness, ev: true }));
report('subscribe to a constant', (await put(a, { ...model, ev: true }))[0]);
report('add a hub', await pairings.add(a, hub, true));
const b = connect();
report('verify as the hub', await hub.verify(b));
report('hub dims', await put(b, { ...brightness, value: 30 }));
await sleep(700);
report('phone is told', a.events.splice(0).map((e) => e.value));
report('hub is not told', b.events.splice(0));
report('phone dims', await put(a, { ...brightness, value: 31 }));
await sleep(700);
report('phone gets no echo', a.events.splice(0));
for (let value = 40; value <= 50; value++) await put(b, { ...brightness, value });
await sleep(700);
const burst = a.events.splice(0).map((e) => e.value);
report('a dragged slider ends with', [burst.at(-1), burst.length < 11]);
await put(a, { ...brightness, ev: false });
await put(b, { ...brightness, value: 20 });
await sleep(500);
report('no events after unsubscribing', a.events.splice(0));

// Pairings
report('list', (await pairings.list(a)).map((x) => [x.id === phone.id ? 'phone' : x.id === hub.id ? 'hub' : '?', x.admin]));
report('add a guest', await pairings.add(a, stranger, false));
const guest = connect();
report('verify as the guest', await stranger.verify(guest));
report('guest can read', (await read(guest, on))[0]);
report('guest cannot list', await pairings.list(guest));
report('remove the hub', await pairings.remove(a, hub));
await Promise.race([b.closing, sleep(3000)]);
report('hub is disconnected', b.closed);
report('hub cannot return', await hub.verify(connect()));
report('remove the phone', await pairings.remove(a, phone));
await Promise.race([a.closing, sleep(3000)]);
report('phone is disconnected', a.closed);
report('guest cannot return', await stranger.verify(connect()));
report('pair again', await stranger.pair(connect(), code));
report('clean up', await pairings.remove(await stranger.connect(port), stranger));

open.forEach((x) => x.close());
process.exit(0);
