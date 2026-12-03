import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFile, readdir } from 'node:fs/promises';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { test } from 'node:test';
import { createOwnershipHandler } from '../functions/cq-ownership/ownership.mjs';

const owner = 'c7100000-0000-4000-8000-000000000001';
const other = 'c7100000-0000-4000-8000-000000000002';
const url = 'https://local.invalid';
const zero = '00'.repeat(16);
const ecdsa = { name: 'ECDSA', hash: 'SHA-256' };
const bearer = id => 'Bearer e30.' + Buffer.from(JSON.stringify({ iss: `${url}/auth/v1`, sub: id,
  role: 'authenticated', amr: [{ method: 'oidc' }] })).toString('base64url') + '.test';
const raw = hex => Buffer.from(hex, 'hex');
const sha = value => createHash('sha256').update(raw(value)).digest('hex');
const board = async () => {
  const pair = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
  const key = Buffer.from(await crypto.subtle.exportKey('raw', pair.publicKey)).toString('hex');
  return { key, device: sha(key), sign: async bytes => Buffer.from(await crypto.subtle.sign(ecdsa, pair.privateKey, bytes)).toString('hex') };
};

async function report(device, { generation = 1, boot = 0x80000000, seq = 1, revision = 0, kind = 0, flags = 0,
  battery = 0, lat = 0, lng = 0, fix = 0, ref = 0, accuracy } = {}) {
  const body = Buffer.alloc(accuracy === undefined ? 40 : 42);
  body.write(accuracy === undefined ? 'CQT1' : 'CQT2');
  body.writeUInt32BE(generation, 4);
  for (const [offset, value] of [[8, boot], [12, seq], [16, revision], [32, fix], [36, ref]]) body.writeUInt32LE(value, offset);
  body[20] = kind;
  body[21] = flags;
  body.writeUInt16LE(battery, 22);
  body.writeInt32LE(lat, 24);
  body.writeInt32LE(lng, 28);
  if (accuracy !== undefined) body.writeUInt16LE(accuracy, 40);
  return { device: device.device, report: body.toString('hex'), signature: await device.sign(body) };
}

async function scan(device, { generation = 1, boot = 0x80000000, seq = 1 } = {}) {
  const body = raw('43515731000000000000000000000000100000000001c8200000000002b7');
  body.writeUInt32BE(generation, 4);
  body.writeUInt32LE(boot, 8);
  body.writeUInt32LE(seq, 12);
  return { device: device.device, report: body.toString('hex'), signature: await device.sign(body) };
}

const argsFor = {
  cq3_claim: ['p_op','p_owner','p_public_key','p_generation','p_body','p_tag_id'],
  cq4_claim: ['p_op','p_owner','p_public_key','p_generation','p_body','p_cap'],
  cqv_claim: ['p_op','p_owner','p_public_key','p_generation','p_body','p_cap'],
  cq4_ack_snapshot: ['p_owner','p_tag_id'],
  cqv_monitor_snapshot: ['p_owner','p_tag_id'],
  cqv_monitor_commit: ['p_owner','p_tag_id','p_config'],
  cqv_key: ['p_device','p_generation'],
  cqv_ingest: ['p_device','p_public_key','p_report'],
  cqv_scan_allow: ['p_device','p_public_key','p_generation','p_boot','p_seq'],
};

const migration = '202612010011_cq_vehicle.sql';
const wifiMigration = '202612020012_cq_vehicle_wifi.sql';
test('CQV contract end to end: SQL roles, real P-256, replay and monitor ACKs', async t => {
  const { PGlite } = await import(process.env.CQ_PGLITE_DIR
    ? pathToFileURL(join(process.env.CQ_PGLITE_DIR, 'dist', 'index.js')) : '@electric-sql/pglite');
  const db = new PGlite();
  t.after(() => db.close());
  await db.exec(`create role anon; create role authenticated; create role service_role;
    create schema auth; create table auth.users(id uuid primary key);
    create function auth.uid() returns uuid language sql stable as $$
      select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
    grant usage on schema auth to anon,authenticated,service_role;`);
  const folder = new URL('../migrations/', import.meta.url);
  const migrations = (await readdir(folder)).filter(name => name.endsWith('.sql')).sort();
  assert.ok(migrations.includes(migration), `Thiếu migration ${migration}`);
  const apply = async name => db.exec(await readFile(new URL(name, folder), 'utf8'));
  for (const name of migrations.filter(name => name < wifiMigration)) await apply(name);
  const { createVehicleHandler } = await import('../functions/cq-vehicle/vehicle.mjs');
  const one = async (q, ...values) => (await db.query(q, values)).rows[0]?.result;
  const as = (role, account, q, ...values) => db.transaction(async tx => {
    await tx.exec(`set local role ${role}`);
    await tx.query(`select set_config('request.jwt.claim.sub',$1,true)`, [account ?? '']);
    return (await tx.query(q, values)).rows[0]?.result;
  });
  const app = (q, ...values) => as('authenticated', owner, q, ...values);
  await db.query('insert into auth.users values ($1),($2)', [owner, other]);
  const group = await one(`insert into public.cq_groups(owner_id,name,enabled) values ($1,'Nhóm',true) returning id as result`, owner);
  const fallback = await one('select id as result from public.cq_groups where owner_id=$1 and is_default', owner);
  let adapterFault, beforeRpc;
  const request = async (dest, { headers, body }) => {
    try {
      const path = new URL(dest).pathname;
      if (path === '/auth/v1/user') {
        const id = [owner, other].find(id => headers.authorization === bearer(id));
        return id ? Response.json({ id, role: 'authenticated', app_metadata: { provider: 'google', providers: ['google'] },
          identities: [{ provider: 'google' }] }) : new Response(null, { status: 401 });
      }
      assert.equal(headers.authorization, 'Bearer local-service');
      const name = path.split('/').at(-1), keys = argsFor[name], data = JSON.parse(body);
      assert.ok(keys && Object.keys(data).every(key => keys.includes(key)), `Unexpected RPC: ${name}`);
      if (beforeRpc?.name === name) {
        const { run } = beforeRpc;
        beforeRpc = undefined;
        await run();
      }
      return Response.json(await as('service_role', null,
        `select public.${name}(${keys.map((key, i) => `${key} => $${i + 1}`).join(',')}) as result`, ...keys.map(key => data[key] ?? null)));
    } catch (error) { adapterFault = error; throw error; }
  };
  const ownership = createOwnershipHandler({ url, anonKey: 'local-anon', serviceKey: 'local-service', request });
  let lookups = 0;
  let location = { location: { lat: 16.1, lng: 108.1234567 }, accuracy: 53.1 };
  const vehicleOptions = { url, serviceKey: 'local-service', request };
  const vehicle = createVehicleHandler({ ...vehicleOptions, geolocate: async aps => {
    assert.equal(aps.length, 2);
    lookups++;
    return location;
  } });
  const own = async (body, status = 200, account = owner) => {
    const res = await ownership(new Request(url, { method: 'POST', headers: account ? { authorization: bearer(account) } : {}, body: JSON.stringify(body) }));
    if (adapterFault) throw adapterFault;
    const result = await res.json();
    assert.equal(res.status, status, `${body.op}: ${JSON.stringify(result)}`);
    return result;
  };
  const sendVehicle = async (handler, body, options = {}) => {
    const res = await handler(new Request(url, { method: 'POST', headers: { 'content-type': 'application/json' },
      body: typeof body === 'string' ? body : JSON.stringify(body), ...options }));
    if (adapterFault) throw adapterFault;
    return res;
  };
  const post = async (body, status = 200, options = {}) => {
    const res = await sendVehicle(vehicle, body, options);
    const text = await res.text();
    assert.equal(res.status, status, status >= 400 && res.ok ? 'unexpected success' : text);
    assert.equal(res.headers.get('cache-control'), 'no-store');
    if (status === 204) assert.equal(text, '');
    if (status !== 200) return text;
    assert.match(res.headers.get('content-type'), /^text\/plain/);
    assert.match(text, /^CQV1\|[0-9]+\|[0-9]+\|[0-2]\|[0-9a-f]{32}\|[0-9]+\|(?:-|[0-9:,]+)\|[NSC]\|[0-9]+\|[0-9]+$/);
    return text.split('|');
  };
  const begin = async (device, prefix = 'cqv', generation = 1, account = owner) => {
    await one('update public.cq3_challenges set expires_at=now() where owner_id=$1', account);
    return (await own({ op: `${prefix}_begin`, public_key: device.key, generation }, 200, account)).challenge;
  };
  const proof = async (device, body, cap, signAs = 'cqv', finishAs = signAs) => ({ op: `${finishAs}_finish`, public_key: device.key,
    proof: body + await device.sign(Buffer.concat([raw(body + cap), Buffer.from(signAs === 'cqv' ? 'cq-vehicle-v1' : '')])) + cap });
  const claim = async (device, cap, prefix = 'cqv', generation = 1, account = owner) =>
    (await own(await proof(device, await begin(device, prefix, generation, account), cap, prefix), 200, account)).tag_id;
  const readBox = id => app('select to_jsonb(v) as result from public.cq_vehicles v where tag_id=$1', id);
  const events = id => app(`select coalesce(jsonb_agg(to_jsonb(e) order by received_at desc,boot desc,seq desc),'[]') as result
    from (select tag_id,boot,seq,kind,flags,battery_mv,lat,lng,fix_at,ref,received_at,wifi_accuracy_m
      from public.cq_vehicle_events where tag_id=$1 order by received_at desc,boot desc,seq desc limit 50) e`, id);
  const move = (id, groupId) => app('select public.cq_edit_tag($1,$2,$3) as result', id, 'Tên', groupId);
  const setMonitor = (id, tag) => app('select public.cqv_set_monitor($1,$2) as result', id, tag);
  const context = tag => app('select public.cqv_monitor_context($1) as result', tag);
  const req = (tag, action) => app('select public.cqv_request($1,$2) as result', tag, action);
  const ack = async (monitor, tag, cfg, status = 200, domain = 'cq-monitor-v1') => own({ op: 'cqv_monitor_ack', tag_id: tag,
    ack: cfg.config.slice(0,8) + await monitor.sign(Buffer.concat([Buffer.from(domain), raw(cfg.token + cfg.config)])) }, status);
  const box = await board(), box2 = await board(), monitor = await board(), peer = await board();
  const cap = 'a3'.repeat(16);
  const body = await begin(box);
  await own(await proof(box, body, cap, 'cq3', 'cqv'), 403);
  await own(await proof(box, body, cap, 'cqv', 'cq3'), 403);
  await own(await proof(box, body, cap, 'cq3'), 403); // Valid ordinary signature, wrong challenge kind.
  assert.equal(await one('select count(*)::int as result from public.cq_devices'), 0);
  const form = await proof(box, body, cap);
  const { tag_id: id } = await own(form);
  assert.deepEqual(await own(form), { step: 'linked', tag_id: id });
  const id2 = await claim(box2, 'a4'.repeat(16));
  const tag = await claim(monitor, '23'.repeat(16), 'cq3');
  const peerTag = await claim(peer, '24'.repeat(16), 'cq3');
  assert.equal(await app('select kind as result from public.cq_tags where id=$1', id), 'vehicle');
  assert.equal(await app('select kind as result from public.cq_tags where id=$1', tag), 'ordinary');
  assert.equal(await as('authenticated', other, 'select tag_id as result from public.cq_vehicles where tag_id=$1', id), undefined);
  await assert.rejects(as('anon', null, 'select tag_id as result from public.cq_vehicles'), { code: '42501' });
  await assert.rejects(app('update public.cq_tags set kind=$1 where id=$2', 'vehicle', tag), { code: '42501' });
  for (const q of ['select public.cq4_context($1)', 'select public.cq4_set_power($1,2)']) await assert.rejects(app(q, id), { code: '42501' });
  await assert.rejects(move(id, group), { code: '23514' });
  await move(id, fallback);
  await own({ op: 'cq3_begin', public_key: box.key, generation: 2 }, 403);
  await own({ op: 'cqv_begin', public_key: monitor.key, generation: 2 }, 403);
  const ordinary = await app('select public.cq4_context($1) as result', tag);
  assert.deepEqual(ordinary.members, []);
  await assert.rejects(setMonitor(id, tag), { code: '42501' });
  await move(tag, group);
  await move(peerTag, group);
  assert.equal((await app('select public.cq4_context($1) as result', tag)).members.length, 2);

  const beforeUpgrade = await report(box2, { kind:2, flags:1, lat:170000000, lng:1080000000, fix:1730000000, ref:1 });
  await post(beforeUpgrade);
  const legacy = (await readBox(id2)).last_fix;
  for (const name of migrations.filter(name => name >= wifiMigration)) await apply(name);
  await t.test('012 upgrade keeps pre-existing GNSS fix bytes and exact replay', async () => {
    assert.equal(await one(`select exists(select from information_schema.columns where table_schema='public'
      and table_name='cq_vehicle_events' and column_name='wifi_accuracy_m') as result`), true, 'Wi-Fi radius column missing');
    assert.deepEqual((await readBox(id2)).last_fix, legacy);
    assert.equal((await events(id2))[0].wifi_accuracy_m, null);
    await post(beforeUpgrade, 204);
    assert.equal((await events(id2)).length, 1);
    assert.equal(await one(`select encode(wire_hash,'hex') as result from public.cq_vehicle_events where tag_id=$1`, id2), sha(beforeUpgrade.report));
  });

  await t.test('permission and strict signed request checks', async () => {
    const input = await report(box);
    for (const role of ['anon', 'authenticated']) {
      await assert.rejects(as(role, owner, 'select public.cqv_key($1,1)', box.device), { code: '42501' });
      await assert.rejects(as(role, owner, 'select public.cqv_ingest($1,$2,$3)', box.device, box.key, input.report), { code: '42501' });
      await assert.rejects(as(role, owner, 'select public.cqv_monitor_snapshot($1,$2)', owner, tag), { code: '42501' });
    }
    for (const role of ['authenticated', 'service_role']) {
      await assert.rejects(as(role, owner, 'select * from cq4_private.monitors'), { code: '42501' });
      await assert.rejects(as(role, owner, 'update public.cq_vehicle_events set flags=0'), { code: '42501' });
    }
    await assert.rejects(app('select wire_hash from public.cq_vehicle_events where tag_id=$1', id2), { code:'42501' });
    await assert.rejects(as('service_role', null, 'select wifi_accuracy_m from public.cq_vehicle_events where tag_id=$1', id2), { code:'42501' });
    await assert.rejects(as('authenticated', other, 'select public.cqv_request($1,$2)', id, 'start'), { code: '42501' });
    await post(JSON.stringify(input) + ' '.repeat(2048), 413);
    for (const bad of [{ ...input, junk: 1 }, { ...input, device: input.device + '\n' },
      { ...input, report: '00' + input.report.slice(2) }, { ...input, signature: 1 }]) await post(bad, 400);
    await post(input, 415, { headers: { 'content-type': 'text/plain' } });
    await post(await report(monitor), 403);
    await post({ ...input, signature: (await report(box2)).signature }, 403);
    for (const bad of [{ boot: 0 }, { seq: 0 }, { kind: 9 }, { ref: 1 }, { kind: 1 }, { lat: 1 }, { flags: 1 },
      { flags: 1, fix: 1730000000, lat: 900000001 }, { flags: 4 }, { flags: 8 }]) await post(await report(box, bad), 400);
    await post(await report(box, { generation: 2 }), 403);
    await post(await report(box, { revision: 2 }), 400);
    assert.deepEqual(await events(id), []);
  });

  await t.test('monitor assignment, signed readiness, explicit restart and cleanup', async () => {
    await assert.rejects(setMonitor(id, id2), { code: '42501' });
    assert.equal(await setMonitor(id, tag), true);
    const pending = await context(tag);
    assert.deepEqual(Object.keys(pending).sort(), ['ble_id','config','token','version']);
    assert.equal(pending.token, '23'.repeat(16));
    assert.equal(raw(pending.config).readUInt32LE(), pending.version);
    assert.equal(pending.config.length, 40);
    assert.notEqual(pending.config.slice(8), zero);
    assert.equal(await setMonitor(id, tag), true);
    assert.deepEqual(await context(tag), pending);
    await assert.rejects(setMonitor(id2, tag), { code: '23505' });
    await assert.rejects(as('authenticated', other, 'select public.cqv_monitor_context($1)', tag), { code: '42501' });
    const ping = await report(box);
    assert.deepEqual((await post(ping)).slice(2,6), ['2','1',zero,'5']);
    await ack(peer, tag, pending, 403);
    await ack(monitor, tag, pending, 403, 'cq4-ack-v1');
    assert.equal((await readBox(id)).monitor_ready, false);
    await setMonitor(id, null);
    await setMonitor(id, tag);
    const restarted = await context(tag);
    assert.equal(restarted.version, pending.version + 2);
    assert.notEqual(restarted.config.slice(8), pending.config.slice(8));
    await ack(monitor, tag, pending, 409);
    assert.deepEqual(await ack(monitor, tag, restarted), { step: 'applied', version: restarted.version });
    assert.equal((await readBox(id)).monitor_ready, true);
    const ready = await readBox(id);
    await ack(monitor, tag, restarted);
    assert.equal((await readBox(id)).revision, ready.revision);
    await post(ping, 204); // Captured before ACK cannot retrieve the now-ready key.
    const next = await report(box, { seq: 3, revision: 2, flags: 16 });
    assert.deepEqual((await post(next)).slice(2,6), [String(ready.revision),'2',restarted.config.slice(8),'5']);
    await post(await report(box, { seq: 2 }), 409);
    await post(ping, 204);
    await post({ ...next, signature: await box.sign(raw(next.report)) }, 204);
    await post(await report(box, { seq: 3, battery: 3749 }), 409);
    const before = await readBox(id);
    await move(tag, fallback);
    assert.equal((await readBox(id)).monitor_id, null);
    assert.equal((await readBox(id)).monitor_ready, false);
    assert.equal((await readBox(id)).revision, before.revision + 1);
    const clear = await context(tag);
    assert.equal(clear.version, restarted.version + 1);
    assert.equal(clear.config.slice(8), zero);
    await ack(monitor, tag, clear);
    await move(tag, group);
    await setMonitor(id2, tag);
    const second = await context(tag);
    assert.equal(second.version, clear.version + 1);
    beforeRpc = { name: 'cqv_monitor_commit', run: () => move(tag, fallback) };
    await ack(monitor, tag, second, 409);
    assert.equal((await readBox(id2)).monitor_id, null);
    await setMonitor(id2, peerTag);
    await own({ op: 'cq3_remove', tag_id: peerTag });
    assert.equal((await readBox(id2)).monitor_id, null);
  });

  await t.test('configuration report, real fix shape, bounded history and server-side command lease', async () => {
    const settings = (interval, list) => app('select public.cqv_settings($1,$2,$3::jsonb) as result', id, interval, JSON.stringify(list));
    const list = [{ days_mask: 1, minute: 0 },{ days_mask: 127, minute: 1439 }];
    for (const [interval, list] of [[60,[]], [5,{}], [5,[{days_mask:0,minute:0}]], [5,[{days_mask:1,minute:1440}]],
      [5,[{days_mask:'1',minute:0}]], [5,Array(9).fill({days_mask:1,minute:0})]]) await assert.rejects(settings(interval, list), { code: '22023' });
    assert.equal(await settings(59,list), true);
    const revision = (await readBox(id)).revision;
    assert.equal(await settings(59,list), true);
    assert.equal((await readBox(id)).revision, revision);
    assert.equal(await req(id,'start'), 1);
    const original = await readBox(id);
    assert.equal(await req(id,'start'), 2);
    assert.ok(Date.parse((await readBox(id)).request_expires_at) >= Date.parse(original.request_expires_at));
    await post(await report(box), 204); // Old exact report never receives new command.
    const check = await post(await report(box, { seq:4, revision, battery:3749 }));
    assert.deepEqual(check.slice(2,9), [String(revision),'0',zero,'59','1:0,127:1439','S','2']);
    assert.ok(Number(check[9]) >= 1 && Number(check[9]) <= 900);
    assert.deepEqual((await post(await report(box, {seq:5, revision,kind:4,flags:64,ref:1}))).slice(7,9), ['S','2']);
    assert.equal((await readBox(id)).request_ack_at, null);
    assert.deepEqual((await post(await report(box, { seq:6, revision, kind:4, flags:64, ref:2 }))).slice(7), ['N','0','0']);
    assert.ok((await readBox(id)).request_ack_at);
    assert.equal(await req(id,'start'), 3);
    assert.equal(await req(id,'cancel'), 4);
    assert.deepEqual((await post(await report(box, { seq:7, revision, kind:6, ref:2 }))).slice(7,9), ['C','4']);
    assert.deepEqual((await post(await report(box, { seq:8, revision, kind:6, ref:4 }))).slice(7), ['N','0','0']);
    assert.ok((await readBox(id)).request_ack_at);
    assert.equal(await req(id,'start'), 5);
    await one(`update public.cq_vehicles set request_expires_at=now()-interval '1 second' where tag_id=$1`, id);
    assert.deepEqual((await post(await report(box, { seq:9, revision }))).slice(7), ['N','0','0']);
    assert.equal((await readBox(id)).request_ack_at, null);
    assert.equal(await req(id,'start'), 6);
    await post(await report(box, { seq:10, revision, flags:3, battery:3749, lat:-123456789, lng:987654321, fix:1730000000 }));
    const fix = (await readBox(id)).last_fix;
    assert.deepEqual(Object.keys(fix).sort(), ['battery_mv','boot','fix_at','flags','kind','lat','lng','received_at','ref','seq','tag_id','wifi_accuracy_m']);
    assert.equal(fix.wifi_accuracy_m, null);
    assert.equal(fix.lat, -12.3456789);
    assert.equal(fix.lng, 98.7654321);
    assert.equal(Date.parse(fix.fix_at), 1730000000000);
    const freshBoot = 0x80000001;
    await post(await report(box, { boot:freshBoot }));
    await post(await report(box, { seq:11 }), 409);
    for (let seq = 2; seq <= 51; seq++) await post(await report(box, { boot:freshBoot, seq }));
    const rows = await events(id), display = await readBox(id);
    assert.equal(rows.length, 50);
    assert.equal(display.applied_revision, revision);
    assert.deepEqual(display.last_fix, fix);
    assert.deepEqual(display.status, rows[0]);
    for (const field of ['lat','lng','fix_at','battery_mv']) assert.equal(display.status[field], null);
    await post(await report(box), 204); // UI pagination does not shorten replay protection.
    assert.equal(await as('authenticated', other, 'select tag_id as result from public.cq_vehicle_events where tag_id=$1 limit 1', id), undefined);
  });

  await t.test('rechecks vehicle claim and revocation in the ingest transaction', async () => {
    const next = await report(box, { boot:0x80000001, seq:52 });
    beforeRpc = { name: 'cqv_ingest', run: () => own({ op:'cq3_remove', tag_id:id }) };
    await post(next, 403);
    assert.deepEqual(await events(id), []);
    assert.equal(await one('select count(*)::int as result from public.cq_vehicle_events where tag_id=$1 and seq=52', id), 0);
    assert.equal(await readBox(id), undefined);
    const replacement = await claim(box, 'a5'.repeat(16), 'cqv', 2, other);
    assert.notEqual(replacement, id);
    await post(next, 403);
    await post(await report(box, { generation:2 }));
    assert.equal(await readBox(replacement), undefined);
    await one('update public.cq_devices set disabled_at=now() where device_id=decode($1,\'hex\')', box.device);
    await post(await report(box, {generation:2, seq:2}), 403);
  });

  await t.test('CQT2 persists Wi-Fi radius without changing point freshness or raw dedup', async () => {
    const fields = { seq:2, kind:2, flags:1, lat:161000000, lng:1081234567, fix:1730000030, ref:1, accuracy:54 };
    const signed = await report(box2, fields);
    await post(signed);
    const firstFix = (await readBox(id2)).last_fix;
    assert.deepEqual([firstFix.lat, firstFix.lng, firstFix.wifi_accuracy_m], [16.1, 108.1234567, 54]);
    assert.equal(Date.parse(firstFix.fix_at), 1730000030000);
    await post({ ...signed, signature: await box2.sign(raw(signed.report)) }, 204);
    await post(await report(box2, { ...fields, accuracy:55 }), 409);
    await post(await report(box2, { ...fields, accuracy:undefined }), 409);
    assert.equal((await events(id2)).length, 2);
    assert.equal(await one(`select encode(wire_hash,'hex') as result from public.cq_vehicle_events where tag_id=$1 and seq=2`, id2), sha(signed.report));
    await post(await report(box2, { ...fields, seq:3, fix:1730000029, kind:5, accuracy:1 }));
    assert.deepEqual((await readBox(id2)).last_fix, firstFix);
    assert.equal((await events(id2)).find(event => event.seq === 3).wifi_accuracy_m, 1);
    await post(await report(box2, { ...fields, seq:4, fix:1730000031, kind:7, accuracy:150 }));
    assert.equal((await readBox(id2)).last_fix.wifi_accuracy_m, 150);
    await post(await report(box2, { ...fields, seq:5, fix:1730000032, accuracy:undefined }));
    assert.equal((await readBox(id2)).last_fix.wifi_accuracy_m, null);
    for (const invalid of [{ accuracy:0 }, { accuracy:151 }, { accuracy:310 }, { kind:6 }, { flags:0, lat:0, lng:0, fix:0 }]) {
      const { report: wire } = await report(box2, { ...fields, seq:6, ...invalid });
      const result = await as('service_role', null, 'select public.cqv_ingest($1,$2,$3) as result', box2.device, box2.key, wire);
      assert.deepEqual(result, { error:'invalid_request' });
    }
    assert.equal((await events(id2)).length, 5);
  });

  await t.test('Wi-Fi scan allowance is service-only and replays cannot age into a lookup', async () => {
    const allow = 'select public.cqv_scan_allow($1,$2,$3,$4,$5) as result';
    for (const role of ['anon','authenticated']) {
      await assert.rejects(as(role, owner, allow, box2.device, box2.key, 1, 1, 1), { code:'42501' });
    }
    for (const role of ['anon','authenticated','service_role']) {
      await assert.rejects(as(role, owner, 'select * from cq4_private.vehicle_wifi_scans'), { code:'42501' });
    }
    assert.deepEqual(await as('service_role', null, allow, box2.device, box2.key, 1, 1, 4294967296), { error:'invalid_request' });
    assert.deepEqual(await as('service_role', null, allow, box2.device, box.key, 1, 1, 1), { error:'not_found' });
    const send = (input, handler = vehicle) => sendVehicle(handler, input);
    const attempt = async options => send(await scan(box2, options));
    const first = await scan(box2, { seq:9 });
    const alternate = await scan(box2, { seq:10 });
    const responses = await Promise.all([send(first), send(alternate)]);
    assert.deepEqual(responses.map(res => res.status).sort(), [200,204]);
    const result = await responses.find(res => res.ok && res.status === 200).text();
    assert.match(result, /^CQW1\|2147483648\|(?:9|10)\|161000000\|1081234567\|54\|[1-9][0-9]*$/);
    assert.equal(lookups, 1);
    const denied = await attempt({ seq:11 });
    assert.equal(denied.status, 204);
    assert.equal(await denied.text(), '');
    const age = () => one(`update cq4_private.vehicle_wifi_scans set last_allowed_at=clock_timestamp()-interval '31 seconds'
      where device_id=decode($1,'hex')`, box2.device);
    await age();
    assert.equal((await send(first)).status, 204);
    assert.equal((await send(alternate)).status, 204);
    assert.equal((await attempt({ seq:11 })).status, 204);
    assert.equal((await attempt({ boot:0x7fffffff, seq:0xffffffff })).status, 204);
    assert.equal((await send(await scan(monitor))).status, 403);
    assert.equal(lookups, 1);
    location = null;
    assert.equal((await attempt({ boot:0x80000001 })).status, 204);
    assert.equal((await attempt({ boot:0x80000001, seq:2 })).status, 204);
    assert.equal(lookups, 2); // Provider miss consumes rate and neither scan creates a telemetry row.
    assert.equal((await events(id2)).length, 5);
    await age();
    const off = createVehicleHandler(vehicleOptions);
    const offline = await scan(box2, { boot:0x80000001, seq:3 });
    assert.equal((await send(offline, off)).status, 204);
    await age();
    assert.equal((await send(offline)).status, 204);
    assert.equal(lookups, 2);
  });

  await t.test('owner Wi-Fi context stays minimal and scan transaction rechecks active generation', async () => {
    const ctx = 'select public.cqv_wifi_context($1) as result';
    const ble = await app('select ble_id as result from public.cq_tags where id=$1', id2);
    assert.deepEqual(await app(ctx, id2), { ble_id:ble, token:'a4'.repeat(16) });
    for (const [role, account, id] of [['anon',null,id2], ['service_role',owner,id2], ['authenticated',null,id2],
      ['authenticated',other,id2], ['authenticated',owner,tag]]) {
      await assert.rejects(as(role, account, ctx, id), { code:'42501' });
    }
    const stale = await scan(box2, { boot:0x80000001, seq:4 });
    beforeRpc = { name:'cqv_scan_allow', run: () => own({ op:'cq3_remove', tag_id:id2 }) };
    const removed = await sendVehicle(vehicle, stale);
    assert.equal(removed.status, 403);
    assert.deepEqual(await removed.json(), { error:'not_found' });
    assert.equal(lookups, 2);
    await assert.rejects(app(ctx, id2), { code:'42501' });
    const newId = await claim(box2, 'a6'.repeat(16), 'cqv', 2, other);
    assert.deepEqual(await as('authenticated', other, ctx, newId), {
      ble_id:await as('authenticated', other, 'select ble_id as result from public.cq_tags where id=$1', newId), token:'a6'.repeat(16),
    });
    await assert.rejects(app(ctx, newId), { code:'42501' });
    assert.equal((await sendVehicle(vehicle, stale)).status, 403);
    location = { location:{ lat:-16.1, lng:108.1 }, accuracy:100 };
    const fresh = await scan(box2, { generation:2, boot:1 });
    await one(`update cq4_private.vehicle_wifi_scans set last_allowed_at=clock_timestamp() where device_id=decode($1,'hex')`, box2.device);
    assert.equal((await sendVehicle(vehicle, fresh)).status, 204); // New claim does not reset rate budget.
    await one(`update cq4_private.vehicle_wifi_scans set last_allowed_at=clock_timestamp()-interval '31 seconds'
      where device_id=decode($1,'hex')`, box2.device);
    assert.equal((await sendVehicle(vehicle, fresh)).status, 204);
    assert.equal((await sendVehicle(vehicle, await scan(box2, { generation:2, boot:1, seq:2 }))).status, 200);
    assert.equal(lookups, 3);
    beforeRpc = { name:'cqv_scan_allow', run: () => one(`update public.cq_devices set disabled_at=now() where device_id=decode($1,'hex')`, box2.device) };
    assert.equal((await sendVehicle(vehicle, await scan(box2, { generation:2, boot:1, seq:3 }))).status, 403);
    await assert.rejects(as('authenticated', other, ctx, newId), { code:'42501' });
    assert.equal(lookups, 3);
  });
});
