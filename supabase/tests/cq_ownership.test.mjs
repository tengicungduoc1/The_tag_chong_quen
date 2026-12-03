import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';

const migrations = ['202611290001_chong_quen.sql', '202611290002_group_config.sql', '202611290003_ownership.sql'];
const owners = ['a0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000002'];
const fromHex = (value) => Buffer.from(value, 'hex');
const hex = (value) => Buffer.from(value).toString('hex');
const ecdsa = { name: 'ECDSA', hash: 'SHA-256' };
const generateKey = () => crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
const sign = (key, data) => crypto.subtle.sign(ecdsa, key, data);

async function openDb(t) {
  const dir = process.env.CQ_PGLITE_DIR;
  const { PGlite } = await import(dir ? pathToFileURL(join(dir, 'dist', 'index.js')).href : '@electric-sql/pglite');
  const db = new PGlite();
  t.after(() => db.close());
  await db.exec(`create role anon; create role authenticated; create role service_role bypassrls;
    create schema auth; create table auth.users(id uuid primary key);
    create function auth.uid() returns uuid language sql stable as
      $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
    grant usage on schema auth to authenticated;
    grant select on auth.users to authenticated;`);
  for (const file of migrations) {
    const sql = await readFile(new URL(`../migrations/${file}`, import.meta.url), 'utf8').catch((error) => {
      if (error.code === 'ENOENT') assert.fail(`Missing ownership migration: ${file}`);
      throw error;
    });
    await db.exec(sql);
  }
  return db;
}

async function register(db, key) {
  const pub = await crypto.subtle.exportKey('raw', key.publicKey);
  const device = hex(await crypto.subtle.digest('SHA-256', pub));
  await db.query('insert into public.cq_devices(device_id, public_key) values($1, $2)', [fromHex(device), new Uint8Array(pub)]);
  return device;
}

async function attach(db, server) {
  const { createOwnershipHandler } = await import('../functions/cq-ownership/ownership.mjs');
  const signingKey = Buffer.from(await crypto.subtle.exportKey('pkcs8', server.privateKey)).toString('base64');
  const url = 'https://local.invalid';
  const authIssuer = 'https://public.invalid/auth/v1';
  const encode = (value) => Buffer.from(JSON.stringify(value)).toString('base64url');
  const tokens = new Map();
  for (const [index, owner] of owners.entries()) {
    const user = { id: owner, role: 'authenticated', app_metadata: { provider: 'google', providers: ['google'] }, identities: [{ provider: 'google' }] };
    const claims = { iss: authIssuer, sub: owner, role: 'authenticated', amr: [{ method: 'oauth' }] };
    const add = (id, extra = {}, profile = {}) => tokens.set(id, {
      token: `Bearer ${encode({ typ: 'JWT', alg: 'HS256' })}.${encode({ ...claims, ...extra })}.Fixture${id}`, user: { ...user, ...profile },
    });
    add(index);
    if (index === 0) {
      add(2, { amr: [{ method: 'password' }] });
      add(3, { iss: `${url}/auth/v1` });
      add(4, { sub: owners[1] });
      add(5, {}, { app_metadata: { provider: 'email', providers: ['email'] }, identities: [{ provider: 'email' }] });
    }
  }
  let calls = 0;
  const request = async (target, init) => {
    calls++;
    assert.equal(init.redirect, 'error');
    if (target === `${url}/auth/v1/user`) {
      assert.equal(init.method, 'GET');
      assert.equal(init.headers.apikey, 'public-fixture');
      const user = [...tokens.values()].find((row) => row.token === init.headers.authorization)?.user;
      return Response.json(user ?? {}, { status: user ? 200 : 401 });
    }
    assert.equal(init.headers.apikey, 'fixture');
    assert.equal(init.method, 'POST');
    assert.equal(init.headers.authorization, 'Bearer fixture');
    const body = JSON.parse(init.body);
    const sql = target === `${url}/rest/v1/rpc/cq_claim_key`
      ? ['select public.cq_claim_key($1) as result', [body.p_device]]
      : ['select public.cq_claim($1,$2,$3,$4,$5,$6,$7) as result',
        [body.p_op, body.p_owner, body.p_device ?? null, body.p_generation ?? null, body.p_entropy ?? null, body.p_body ?? null, body.p_tag_id ?? null]];
    assert.ok([`${url}/rest/v1/rpc/cq_claim_key`, `${url}/rest/v1/rpc/cq_claim`].includes(target));
    const { rows: [{ result }] } = await db.query(...sql);
    return Response.json(result);
  };
  const options = { url, authIssuer, anonKey: 'public-fixture', serviceKey: 'fixture', request };
  const handler = createOwnershipHandler({ ...options, signingKey });
  const invoke = (body, token = 0, target = handler) => target(new Request(`${url}/functions/v1/cq-ownership`, {
    method: 'POST', headers: { authorization: tokens.get(token)?.token ?? `${tokens.get(0).token}bad` }, body: JSON.stringify(body),
  }));
  return {
    createOwnershipHandler, options, invoke, count: () => calls,
    async op(status, body, owner = 0) {
      const res = await invoke(body, owner);
      const out = await res.json();
      assert.equal(res.status, status, JSON.stringify(out));
      return out;
    },
  };
}

async function envelope(response, step, kind, server, device, generation, previous) {
  assert.equal(response.step, step);
  assert.match(response.envelope, /^[0-9a-f]{330}$/);
  const bytes = fromHex(response.envelope);
  assert.equal(bytes[0], kind);
  assert.equal(hex(bytes.subarray(1, 33)), device);
  assert.equal(bytes.readUInt32BE(33), generation);
  if (previous) assert.deepEqual(bytes.subarray(1, 101), previous.subarray(1, 101));
  assert.equal(await crypto.subtle.verify(ecdsa, server.publicKey, bytes.subarray(101), bytes.subarray(0, 101)), true);
  return bytes;
}

async function reply(bytes, kind, key, change) {
  const payload = Buffer.from(bytes.subarray(0, 101));
  payload[0] = kind;
  if (change !== undefined) payload[change] ^= 1;
  return hex(Buffer.concat([payload, Buffer.from(await sign(key.privateKey, payload))]));
}

test('existing SQL and CQ2 ownership permissions, recovery, reset and archived history', async (t) => {
  const db = await openDb(t);
  for (const file of ['ownership.sql', 'group_config.sql']) {
    await db.exec(await readFile(new URL(file, import.meta.url), 'utf8'));
  }
  await db.query('insert into auth.users(id) values ($1), ($2)', owners);
  const server = await generateKey(), hardware = await generateKey(), wrong = await generateKey();
  const device = await register(db, hardware);
  const { op, invoke, createOwnershipHandler, options, count } = await attach(db, server);
  const begin = (generation, id = device) => ({ op: 'begin', device: id, generation });
  const error = async (status, body, expected, owner = 0) => assert.deepEqual(await op(status, body, owner), { error: expected });
  const tags = async () => (await db.query("select id, owner_id, revoked_at from public.cq_tags where name='Thẻ mới' order by owner_id, id")).rows;

  await error(401, begin(1), 'unauthenticated', 9);
  await error(403, begin(1), 'forbidden', 2);
  await error(401, begin(1), 'unauthenticated', 3);
  await error(401, begin(1), 'unauthenticated', 4);
  await error(403, begin(1), 'forbidden', 5);
  await error(400, begin(0), 'invalid_request');
  await error(400, begin(2147483648), 'invalid_request');
  await error(400, begin(1, device.toUpperCase()), 'invalid_request');
  await error(403, begin(1, '00'.repeat(32)), 'unprovisioned');
  const absent = createOwnershipHandler(options);
  const before = count();
  assert.equal((await invoke(begin(1), 0, absent)).status, 503);
  assert.equal(count(), before);

  const old = await envelope(await op(200, begin(1)), 'challenge', 1, server, device, 1);
  await error(429, begin(1), 'rate_limited');
  await db.exec("update public.cq_claim_challenges set expires_at=clock_timestamp()-interval '1 second'");
  await error(409, { op: 'proof', envelope: await reply(old, 2, hardware) }, 'challenge_expired');
  const challenge = await envelope(await op(200, begin(1)), 'challenge', 1, server, device, 1);
  const other = await envelope(await op(200, begin(1), 1), 'challenge', 1, server, device, 1);
  assert.notDeepEqual(challenge.subarray(37, 101), old.subarray(37, 101));
  assert.notDeepEqual(challenge.subarray(37, 101), other.subarray(37, 101));
  await error(403, { op: 'proof', envelope: await reply(challenge, 2, wrong) }, 'invalid_proof');
  await error(403, { op: 'proof', envelope: await reply(challenge, 2, hardware, 37) }, 'invalid_proof');
  await error(403, { op: 'proof', envelope: await reply(challenge, 2, hardware) }, 'invalid_proof', 1);

  const proof = { op: 'proof', envelope: await reply(challenge, 2, hardware) };
  const ticket = await envelope(await op(200, proof), 'ticket', 3, server, device, 1, challenge);
  await error(409, { op: 'proof', envelope: await reply(other, 2, hardware) }, 'claim_conflict', 1);
  await error(409, begin(1), 'claim_conflict', 1);
  await envelope(await op(200, begin(1)), 'ticket', 3, server, device, 1, ticket);
  await op(200, proof);
  assert.deepEqual(await tags(), []);
  await error(409, { op: 'ack', envelope: await reply(ticket, 6, hardware) }, 'claim_conflict');
  await error(400, { op: 'finish', envelope: proof.envelope }, 'invalid_request');
  await error(403, { op: 'finish', envelope: await reply(ticket, 4, wrong) }, 'invalid_proof');
  await error(403, { op: 'finish', envelope: await reply(ticket, 4, hardware, 100) }, 'invalid_proof');

  const finish = { op: 'finish', envelope: await reply(ticket, 4, hardware) };
  const commit = await envelope(await op(200, finish), 'commit', 5, server, device, 1, ticket);
  await envelope(await op(200, begin(1)), 'commit', 5, server, device, 1, commit);
  await op(200, finish);
  const first = (await tags())[0];
  assert.equal(first.owner_id, owners[0]);
  assert.equal((await tags()).length, 1);
  const observer = (await db.query(`insert into public.cq_tags(owner_id,group_id,name)
    select owner_id,id,'Thẻ quan sát' from public.cq_groups where owner_id=$1 and is_default returning id`, [owners[0]])).rows[0].id;
  await db.query(`insert into public.cq_observations(owner_id,tag_id,observer_id,observed_at,state,report_id)
    values($1,$2,$3,now(),'seen',gen_random_uuid())`, [owners[0], first.id, observer]);
  await error(403, { op: 'ack', envelope: await reply(commit, 6, wrong) }, 'invalid_proof');
  await error(403, { op: 'ack', envelope: await reply(commit, 6, hardware, 53) }, 'invalid_proof');
  const ack = { op: 'ack', envelope: await reply(commit, 6, hardware) };
  assert.deepEqual(await op(200, ack), { step: 'linked' });
  assert.deepEqual(await op(200, ack), { step: 'linked' });
  await error(403, { op: 'remove', tag_id: first.id }, 'not_found', 1);

  const second = await envelope(await op(200, begin(2)), 'challenge', 1, server, device, 2);
  await db.query("update public.cq_claim_challenges set expires_at=clock_timestamp()-interval '1 second' where owner_id=$1", [owners[1]]);
  const third = await envelope(await op(200, begin(3), 1), 'challenge', 1, server, device, 3);
  await envelope(await op(200, begin(1)), 'commit', 5, server, device, 1, commit);
  await op(200, { op: 'proof', envelope: await reply(second, 2, hardware) });
  assert.deepEqual(await tags(), [first]);
  const final = await envelope(await op(200, { op: 'proof', envelope: await reply(third, 2, hardware) }, 1), 'ticket', 3, server, device, 3, third);
  await error(409, { op: 'finish', envelope: await reply(second, 4, hardware) }, 'stale_generation');
  assert.deepEqual(await tags(), [first]);
  await op(200, { op: 'finish', envelope: await reply(final, 4, hardware) }, 1);
  const archived = await tags();
  assert.equal(archived.length, 2);
  assert.equal(archived[0].id, first.id);
  assert.ok(archived[0].revoked_at);
  assert.equal(archived[1].owner_id, owners[1]);
  assert.notEqual(archived[1].id, first.id);
  assert.equal(archived[1].revoked_at, null);
  assert.deepEqual(await op(200, { op: 'remove', tag_id: archived[1].id }, 1), { step: 'removed' });
  assert.deepEqual(await op(200, { op: 'remove', tag_id: archived[1].id }, 1), { step: 'removed' });
  assert.ok((await tags()).every((tag) => tag.revoked_at));
  await error(409, begin(3), 'stale_generation', 1);
  await error(409, { op: 'ack', envelope: await reply(final, 6, hardware) }, 'stale_generation', 1);

  assert.equal((await db.query("select has_function_privilege('service_role','public.cq_claim(text,uuid,text,integer,text,text,uuid)','execute') as ok")).rows[0].ok, true);
  await db.exec('set role authenticated');
  await db.query("select set_config('request.jwt.claim.sub',$1,false)", [owners[0]]);
  assert.deepEqual(await tags(), [archived[0]]);
  assert.equal((await db.query("select count(*)::int as n from public.cq_tags where revoked_at is null and name='Thẻ mới'")).rows[0].n, 0);
  assert.equal((await db.query('select tag_id from public.cq_observations where observer_id=$1', [observer])).rows[0].tag_id, first.id);
  await assert.rejects(db.exec('select * from public.cq_devices'), { code: '42501' });
  await assert.rejects(db.exec('select * from public.cq_claim_challenges'), { code: '42501' });
  await assert.rejects(db.exec('select public.cq_claim_key(null)'), { code: '42501' });
  await assert.rejects(db.exec('select public.cq_claim(null,null)'), { code: '42501' });
  await assert.rejects(db.exec('update public.cq_tags set revoked_at=null'), { code: '42501' });
  await db.exec('reset role; set role anon');
  await assert.rejects(db.exec('select public.cq_claim_key(null)'), { code: '42501' });
  await assert.rejects(db.exec('select public.cq_claim(null,null)'), { code: '42501' });
  await db.exec('reset role; set role service_role');
  assert.equal((await db.query('select public.cq_claim_key($1) as key', [device])).rows[0].key.length, 130);
  await assert.rejects(db.exec('select * from public.cq_devices'), { code: '42501' });
  await db.exec('reset role');
  await db.exec('update public.cq_devices set disabled_at=clock_timestamp()');
  await error(403, begin(4), 'unprovisioned');
  await error(403, ack, 'unprovisioned');
});
