import assert from 'node:assert/strict';
import { test } from 'node:test';

const module = await import('../functions/cq-vehicle/vehicle.mjs').catch(error => {
  if (error.code !== 'ERR_MODULE_NOT_FOUND') throw error;
  return {};
});
const url = 'https://supabase.invalid';
const hex = bytes => Buffer.from(bytes).toString('hex');
const reply = 'CQV1|1760000000|4|0|00000000000000000000000000000000|5|127:420|N|0|0';
const errorCode = async response => (await response.json()).error;
const scan = () => Buffer.from('43515731000000110700000009000000100000000001c8200000000002b7', 'hex');

async function setup() {
  assert.equal(typeof module.createVehicleHandler, 'function', 'vehicle Edge handler must exist');
  const keys = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
  const publicBytes = await crypto.subtle.exportKey('raw', keys.publicKey);
  const publicKey = hex(publicBytes);
  const device = hex(await crypto.subtle.digest('SHA-256', publicBytes));
  const bytes = new Uint8Array(40);
  bytes.set(new TextEncoder().encode('CQT1'));
  const view = new DataView(bytes.buffer);
  view.setUint32(4, 17);
  view.setUint32(8, 0x12345678, true);
  view.setUint32(12, 5, true);
  view.setUint32(16, 4, true);
  bytes[20] = 2;
  bytes[21] = 3;
  view.setUint16(22, 3910, true);
  view.setInt32(24, 107500000, true);
  view.setInt32(28, 1067000000, true);
  view.setUint32(32, 1760000000, true);
  view.setUint32(36, 2, true);
  const sign = async data => ({
    device, report: hex(data), signature: hex(await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, keys.privateKey, data)),
  });
  const body = await sign(bytes);
  const calls = [];
  const stored = [];
  const state = { publicKey, reply, keyResult: null, ingestResult: null, fail: null };
  const request = async (address, options) => {
    const path = new URL(address).pathname;
    calls.push({ path, options, args: JSON.parse(options.body) });
    assert.equal(options.method, 'POST');
    assert.equal(options.redirect, 'error');
    assert.equal(new Headers(options.headers).get('apikey'), 'service-fixture');
    assert.equal(new Headers(options.headers).get('authorization'), 'Bearer service-fixture');
    assert.equal(new Headers(options.headers).get('content-type'), 'application/json');
    if (state.fail) return new Response('', { status: state.fail });
    if (path === '/rest/v1/rpc/cqv_key') {
      return Response.json(state.keyResult ?? { public_key: state.publicKey });
    }
    if (path === '/rest/v1/rpc/cqv_scan_allow') return Response.json({ allowed: true });
    assert.equal(path, '/rest/v1/rpc/cqv_ingest');
    if (state.ingestResult) return Response.json(state.ingestResult);
    const report = calls.at(-1).args.p_report;
    const previous = stored.find(value => value.slice(16, 32) === report.slice(16, 32));
    if (previous) return Response.json(previous === report ? { duplicate: true } : { error: 'report_conflict' });
    stored.push(report);
    return Response.json({ reply: state.reply });
  };
  const handler = module.createVehicleHandler({ url, serviceKey: 'service-fixture', request });
  const raw = (content, init = {}) => handler(new Request(`${url}/functions/v1/cq-vehicle`, {
    method: 'POST', headers: { 'content-type': 'application/json' }, body: content, ...init,
  }));
  const send = input => raw(JSON.stringify(input));
  return { body, bytes, sign, calls, stored, state, raw, send, handler, publicKey, device, request };
}

test('signed report reaches each RPC once; exact duplicate gets 204 without reply', async () => {
  const { body, send, calls, stored, publicKey, device } = await setup();
  const first = await send(body);
  assert.equal(first.status, 200);
  assert.match(first.headers.get('content-type'), /^text\/plain(?:;|$)/i);
  assert.equal(first.headers.get('cache-control'), 'no-store');
  assert.equal(await first.text(), reply);
  assert.deepEqual(calls.map(call => call.path), ['/rest/v1/rpc/cqv_key', '/rest/v1/rpc/cqv_ingest']);
  assert.deepEqual(calls[0].args, { p_device: device, p_generation: 17 });
  assert.deepEqual(calls[1].args, { p_device: device, p_public_key: publicKey, p_report: body.report });
  const duplicate = await send(body);
  assert.equal(duplicate.status, 204);
  assert.equal(await duplicate.text(), '');
  assert.equal(calls.length, 4);
  assert.deepEqual(stored, [body.report]);
});

test('same boot and sequence with different signed bytes is conflict, never a duplicate ACK', async () => {
  const { body, bytes, sign, send, calls, stored } = await setup();
  assert.equal((await send(body)).status, 200);
  const changed = bytes.slice();
  new DataView(changed.buffer).setUint16(22, 4000, true);
  const conflict = await send(await sign(changed));
  assert.equal(conflict.status, 409);
  assert.equal(await errorCode(conflict), 'report_conflict');
  assert.deepEqual(stored, [body.report]);
  assert.equal(calls.filter(call => call.path.endsWith('/cqv_ingest')).length, 2);
});

test('malformed, oversized and non-POST requests never reach RPC', async () => {
  const { body, raw, send, calls, handler } = await setup();
  const variants = [
    { ...body, device: body.device.toUpperCase() },
    { ...body, device: body.device + '\n' },
    { ...body, report: body.report.slice(0, -2) },
    { ...body, report: body.report.toUpperCase() },
    { ...body, signature: body.signature + '\n' },
    { ...body, signature: 'z'.repeat(128) },
    { ...body, extra: 1 },
    [],
    null,
  ];
  for (const input of variants) assert.equal((await send(input)).status, 400);
  assert.equal((await raw('{')).status, 400);
  assert.equal((await raw('x'.repeat(2049))).status, 413);
  const oversizedStream = new ReadableStream({ start(c) { c.enqueue(new Uint8Array(2049)); c.close(); } });
  assert.equal((await raw(oversizedStream, { duplex: 'half' })).status, 413);
  assert.equal((await raw(JSON.stringify(body), { headers: { 'content-type': 'text/plain' } })).status, 415);
  assert.equal((await handler(new Request(url, { method: 'GET' }))).status, 405);
  assert.equal((await handler(new Request(url, { method: 'OPTIONS' }))).status, 405);
  assert.equal(calls.length, 0);
});

test('signed malformed telemetry is rejected before key lookup', async () => {
  const { bytes, sign, send, calls } = await setup();
  const cases = [
    b => { b[0] ^= 1; },
    b => { new DataView(b.buffer).setUint32(4, 0); },
    b => { new DataView(b.buffer).setUint32(4, 0x80000000); },
    b => { new DataView(b.buffer).setUint32(8, 0, true); },
    b => { new DataView(b.buffer).setUint32(12, 0, true); },
    b => { new DataView(b.buffer).setUint16(22, 2499, true); },
    b => { new DataView(b.buffer).setUint16(22, 4501, true); },
    b => { new DataView(b.buffer).setUint32(36, 0, true); },
    b => { new DataView(b.buffer).setUint32(32, 1704067199, true); },
    b => { new DataView(b.buffer).setUint32(32, Math.floor(Date.now() / 1000) + 3600, true); },
    b => { b[20] = 9; },
    b => { b[20] = 0; }, // status must have zero reference
    b => { b[21] &= ~1; }, // no fix requires zero location and fix time
    b => { new DataView(b.buffer).setInt32(24, 900000001, true); },
    b => { new DataView(b.buffer).setInt32(28, -1800000001, true); },
    b => { new DataView(b.buffer).setUint32(32, 0, true); },
  ];
  for (const change of cases) {
    const candidate = bytes.slice();
    change(candidate);
    assert.equal((await send(await sign(candidate))).status, 400);
  }
  assert.equal(calls.length, 0);
});

test('unverified signature, unknown key and mismatched identity never reach ingest', async () => {
  const { body, send, calls, stored, state } = await setup();
  const tampered = { ...body, signature: (body.signature[0] === '0' ? '1' : '0') + body.signature.slice(1) };
  assert.equal((await send(tampered)).status, 403);
  const modifiedReport = Buffer.from(body.report, 'hex');
  modifiedReport.writeUInt32LE(3, 36);
  assert.equal((await send({ ...body, report: hex(modifiedReport) })).status, 403);
  const other = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
  state.publicKey = hex(await crypto.subtle.exportKey('raw', other.publicKey));
  assert.equal((await send(body)).status, 503);
  state.keyResult = { error: 'not_found' };
  assert.equal((await send(body)).status, 403);
  state.keyResult = null;
  state.publicKey = '04' + '00'.repeat(64);
  assert.equal((await send(body)).status, 503);
  assert.ok(calls.every(call => call.path.endsWith('/cqv_key')));
  assert.deepEqual(stored, []);
});

test('signed Wi-Fi lookup consumes allowance and uses request time, not provider time', async t => {
  const { sign, request } = await setup();
  const wire = scan();
  const scans = new Set();
  let lookups = 0;
  let now = 1760000000123;
  t.mock.method(Date, 'now', () => now);
  let providerResult = {location:{lat:16.1,lng:108.1234567},accuracy:53.1};
  const handler = module.createVehicleHandler({url, serviceKey:'service-fixture', geolocate: async aps => {
    lookups++;
    now += 5000;
    assert.deepEqual(aps,[{macAddress:'10:00:00:00:00:01',signalStrength:-56},{macAddress:'20:00:00:00:00:02',signalStrength:-73}]);
    return providerResult;
  }, request:async (address,options) => {
    if (!address.endsWith('/cqv_scan_allow')) return request(address,options);
    const args=JSON.parse(options.body);
    assert.ok(args.p_device && args.p_public_key);
    assert.equal(args.p_generation,17);
    assert.equal(args.p_boot,7);
    if (scans.has(args.p_seq)) return Response.json({allowed:false});
    scans.add(args.p_seq);
    return Response.json({allowed:true});
  }});
  const send = input => handler(new Request(url,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(input)}));
  const good=await sign(wire);
  const tampered={...good,signature:(good.signature[0]==='0'?'1':'0')+good.signature.slice(1)};
  assert.equal((await send(tampered)).status,403);
  assert.equal(lookups,0);
  const estimate=await send(good);
  assert.equal(estimate.status,200);
  assert.match(estimate.headers.get('content-type'), /^text\/plain/);
  assert.equal(estimate.headers.get('cache-control'), 'no-store');
  assert.equal(await estimate.text(), 'CQW1|7|9|161000000|1081234567|54|1760000000');
  assert.equal((await send(good)).status,204);
  assert.equal(lookups,1);
  for (const miss of [null, {...providerResult,fallback:'ipf'}, {...providerResult,fallback:'lacf'},
    {...providerResult,accuracy:150.01}, {...providerResult,accuracy:'54'}, {...providerResult,accuracy:0},
    {...providerResult,location:{lat:16.1,lng:181}}, {...providerResult,source:'cell'}]) {
    providerResult=miss;
    wire.writeUInt32LE(wire.readUInt32LE(12)+1,12);
    const response = await send(await sign(wire));
    assert.equal(response.status,204);
    assert.equal(await response.text(),'');
  }
  wire[16] |= 2;
  assert.equal((await send(await sign(wire))).status,400);
  assert.equal(lookups,9);
});

test('malformed Wi-Fi scan records never reach key lookup', async () => {
  const { sign, send, calls } = await setup();
  const nine = Buffer.alloc(79);
  scan().copy(nine, 0, 0, 16);
  for (let i = 0; i < 9; i++) {
    nine[16 + i * 7] = 0x10;
    nine[21 + i * 7] = i + 1;
    nine.writeInt8(-50, 22 + i * 7);
  }
  const variants = [scan().subarray(0,23), scan().subarray(0,29), nine];
  for (const alter of [
    b => b.writeUInt32BE(0,4), b => b.writeUInt32BE(0x80000000,4),
    b => b.writeUInt32LE(0,8), b => b.writeUInt32LE(0,12),
    b => b.fill(0,16,22), b => { b[16] |= 1; }, b => { b[16] |= 2; },
    b => b.copy(b,23,16,22), b => b.writeInt8(-128,22), b => b.writeInt8(-9,22),
  ]) {
    const wire = scan();
    alter(wire);
    variants.push(wire);
  }
  for (const wire of variants) assert.equal((await send(await sign(wire))).status,400);
  assert.deepEqual(calls,[]);
  // Eight otherwise valid APs reach lookup; RSSI endpoints are inclusive.
  const eight = nine.subarray(0,72);
  eight.writeInt8(-127,22);
  eight.writeInt8(-10,29);
  assert.equal((await send(await sign(eight))).status,204); // Provider is off.
  assert.deepEqual(calls.map(call => call.path), ['/rest/v1/rpc/cqv_key','/rest/v1/rpc/cqv_scan_allow']);
});

test('Ichnaea transport requires configured HTTPS, sends only Wi-Fi data, and bounds the response', async () => {
  const { sign, request } = await setup();
  assert.equal(typeof module.createWifiGeolocator, 'function');
  const endpoint = 'https://provider.invalid/v1/geolocate';
  const calls = [];
  let providerReply = () => Response.json({ location: { lat: -0.00000001, lng: -11.1234567 }, accuracy: 150 });
  const transport = async (address, options) => {
    calls.push({ address: String(address), options });
    return providerReply(options.signal);
  };
  for (const address of [undefined, '', 'http://provider.invalid', 'https://user@provider.invalid', '/v1/geolocate']) {
    assert.equal(module.createWifiGeolocator(address, 'fixture-geo-token', transport), undefined);
  }
  const handler = module.createVehicleHandler({ url, serviceKey: 'service-fixture',
    request: (address, options) => address.endsWith('/cqv_scan_allow') ? Response.json({ allowed: true }) : request(address, options),
    geolocate: module.createWifiGeolocator(endpoint, 'fixture-geo-token', transport),
  });
  const body = await sign(scan());
  const send = () => handler(new Request(url, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) }));
  const fix = await send();
  assert.equal(fix.status, 200);
  assert.match(await fix.text(), /^CQW1\|7\|9\|0\|-111234567\|150\|[1-9][0-9]*$/);
  assert.equal(calls[0].address, endpoint);
  assert.equal(calls[0].options.method, 'POST');
  assert.equal(calls[0].options.redirect, 'error');
  assert.deepEqual(Object.fromEntries(new Headers(calls[0].options.headers)), {
    authorization: 'Bearer fixture-geo-token', 'content-type': 'application/json',
  });
  assert.deepEqual(JSON.parse(calls[0].options.body), { wifiAccessPoints: [
    { macAddress: '10:00:00:00:00:01', signalStrength: -56 }, { macAddress: '20:00:00:00:00:02', signalStrength: -73 },
  ], considerIp: false, fallbacks: { ipf: false, lacf: false } });
  let cancelled = false;
  providerReply = () => new Response(new ReadableStream({
    start(controller) { controller.enqueue(new Uint8Array(8192)); }, cancel() { cancelled = true; },
  }));
  assert.equal((await send()).status, 204);
  assert.equal(cancelled, true);
  providerReply = () => new Response(null, { status: 429 });
  assert.equal((await send()).status, 204);
  providerReply = signal => new Response(new ReadableStream({
    start(controller) { signal.addEventListener('abort', () => controller.error(signal.reason), { once: true }); },
  }));
  // Keep the process alive while fetch's unref'ed timeout aborts a stalled body.
  const guard = setTimeout(() => {}, 6000);
  try {
    assert.equal((await send()).status, 204);
    assert.equal(calls.at(-1).options.signal.aborted, true);
  } finally { clearTimeout(guard); }
});

test('Wi-Fi telemetry requires a signed radius and a position event', async () => {
  const { bytes,sign,send,stored }=await setup();
  const packet=Buffer.concat([Buffer.from(bytes),Buffer.from([54,0])]);
  packet.write('CQT2',0);
  assert.equal((await send(await sign(packet))).status,200);
  assert.equal(stored[0].slice(-4),'3600');
  packet[20]=4;
  assert.equal((await send(await sign(packet))).status,400);
  packet[20]=5; packet[40]=151;
  assert.equal((await send(await sign(packet))).status,400);
});

test('Edge entry point opts in only through server settings', async t => {
  const { sign, request } = await setup();
  const env = { SUPABASE_URL:url, SUPABASE_SERVICE_ROLE_KEY:'service-fixture' };
  let dispatch;
  globalThis.Deno = { env:{ get:name => env[name] }, serve:handler => { dispatch = handler; } };
  t.after(() => { delete globalThis.Deno; });
  let calls = 0;
  t.mock.method(globalThis, 'fetch', async (address, options) => {
    if (String(address).endsWith('/cqv_scan_allow')) return Response.json({ allowed:true });
    if (String(address) === 'https://provider.invalid/v1/geolocate') {
      assert.equal(new Headers(options.headers).get('authorization'), null);
      calls++;
      return Response.json({ location:{ lat:16.1, lng:108.1 }, accuracy:75 });
    }
    return request(address, options);
  });
  const body = JSON.stringify(await sign(scan()));
  const post = () => dispatch(new Request(url, { method:'POST', headers:{ 'content-type':'application/json' }, body }));
  await import('../functions/cq-vehicle/index.ts?geo-off');
  const off = await post();
  assert.equal(off.status, 204);
  assert.equal(await off.text(), '');
  assert.equal(calls, 0);
  env.CQV_WIFI_GEO_URL = 'https://provider.invalid/v1/geolocate';
  await import('../functions/cq-vehicle/index.ts?geo-on');
  assert.equal((await post()).status, 200);
  assert.equal(calls, 1);
});

test('valid no-fix reports and active command replies keep exact bytes', async () => {
  const { bytes, sign, send, state } = await setup();
  bytes[20] = 0;
  bytes[21] = 0;
  bytes.fill(0, 24, 40);
  state.reply = 'CQV1|1760000000|5|2|0123456789abcdef0123456789abcdef|59|1:0,64:1439|S|17|900';
  const response = await send(await sign(bytes));
  assert.equal(response.status, 200);
  assert.equal(await response.text(), state.reply);
});

test('transport failure is not retried and no credential is returned', async () => {
  const { body, device, publicKey } = await setup();
  const calls = [];
  const handler = module.createVehicleHandler({
    url, serviceKey: 'service-fixture', request: async (address, options) => {
      calls.push({ address, options });
      if (address.endsWith('/cqv_key')) return Response.json({ public_key: publicKey });
      throw new Error('service-fixture must never appear in reply');
    },
  });
  const response = await handler(new Request(url, {
    method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body),
  }));
  assert.equal(response.status, 503);
  assert.equal(await errorCode(response), 'unavailable');
  assert.equal(calls.length, 2);
  assert.deepEqual(JSON.parse(calls[1].options.body), { p_device: device, p_public_key: publicKey, p_report: body.report });
});

test('RPC errors, malformed results and malformed command lines never ACK', async () => {
  const { body, send, state, stored } = await setup();
  state.ingestResult = { error: 'report_conflict' };
  let response = await send(body);
  assert.equal(response.status, 409);
  assert.equal(await errorCode(response), 'report_conflict');
  state.ingestResult = { duplicate: true, reply };
  assert.equal((await send(body)).status, 503);
  state.ingestResult = null;
  for (const invalid of [
    reply + '\n', reply.replace('|N|0|0', '|N|1|0'), reply.replace('|N|0|0', '|S|1|901'),
    reply.replace('|0|00000000000000000000000000000000|', '|1|00000000000000000000000000000001|'),
    reply.replace('|0|00000000000000000000000000000000|', '|2|00000000000000000000000000000000|'),
    reply.replace('|4|0|', '|0|0|'),
    reply.replace('|127:420|', '|128:420|'), reply.replace('|127:420|', '|1:1440|'),
    reply.replace('|5|127:420|', '|60|127:420|'), reply.replace('CQV1', 'CQV2'),
  ]) {
    state.ingestResult = { reply: invalid };
    assert.equal((await send(body)).status, 503, invalid);
  }
  assert.deepEqual(stored, []);
  state.ingestResult = null;
  state.fail = 429;
  assert.equal((await send(body)).status, 429);
  state.fail = 500;
  assert.equal((await send(body)).status, 503);
});
