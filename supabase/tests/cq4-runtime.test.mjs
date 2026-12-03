import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFile, readdir } from 'node:fs/promises';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { test } from 'node:test';
import { createOwnershipHandler } from '../functions/cq-ownership/ownership.mjs';

const pglite = process.env.CQ_PGLITE_DIR;
const { PGlite } = pglite ? await import(pathToFileURL(join(pglite, 'dist', 'index.js'))) : await import('@electric-sql/pglite');
const a = 'c4000000-0000-4000-8000-000000000001';
const b = 'c4000000-0000-4000-8000-000000000002';
const url = 'https://local.invalid';
const hex = bytes => Buffer.from(bytes).toString('hex');
const bytes = str => Buffer.from(str, 'hex');
const sha256 = data => createHash('sha256').update(data).digest();
const signing = { name: 'ECDSA', hash: 'SHA-256' };
const zeros = '00'.repeat(16);
const board = async () => {
  const keys = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
  const raw = await crypto.subtle.exportKey('raw', keys.publicKey);
  return { public_key: hex(raw), sign: async data => hex(await crypto.subtle.sign(signing, keys.privateKey, data)) };
};
const expectedId = (device, generation) => {
  const epoch = Buffer.alloc(4);
  epoch.writeUInt32BE(generation);
  return `CQ-${hex(sha256(Buffer.concat([sha256(bytes(device.public_key)), epoch])).subarray(0, 8)).toUpperCase()}`;
};
const makeAck = async (device, ctx, token = ctx.token) => ctx.config.slice(0, 8) + await device.sign(
  Buffer.concat([Buffer.from('cq4-ack-v1'), bytes(token), bytes(ctx.config)]),
);
const bearer = id => 'e30.' + Buffer.from(JSON.stringify({ iss: `${url}/auth/v1`, sub: id,
  role: 'authenticated', amr: [{ method: 'oidc' }] })).toString('base64url') + '.test';

async function fixture(run) {
  const db = new PGlite();
  try {
    await db.exec(`create role anon; create role authenticated; create role service_role;
      create schema auth; create table auth.users(id uuid primary key);
      create function auth.uid() returns uuid language sql stable as
      $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
      grant usage on schema auth to anon,authenticated,service_role;`);
    const migrations = new URL('../migrations/', import.meta.url);
    for (const name of (await readdir(migrations)).filter(n => n.endsWith('.sql')).sort()) {
      await db.exec(await readFile(new URL(name, migrations), 'utf8'));
    }
    const sql = (query, ...args) => db.query(query, args);
    const one = async (...args) => (await sql(...args)).rows[0]?.result;
    const as = async (role, owner, query, ...args) => {
      await db.exec(`set role ${role}`);
      try {
        await sql(`select set_config('request.jwt.claim.sub',$1,false)`, owner ?? '');
        return await one(query, ...args);
      } finally { await db.exec('reset role'); }
    };
    await sql('insert into auth.users values ($1),($2)', a, b);
    const rpcs = {
      cq3_claim: ['p_op','p_owner','p_public_key','p_generation','p_body','p_tag_id'],
      cq4_claim: ['p_op','p_owner','p_public_key','p_generation','p_body','p_cap'],
      cq4_ack_snapshot: ['p_owner','p_tag_id'],
      cq4_ack_commit: ['p_owner','p_tag_id','p_version','p_config'],
    };
    let beforeCommit;
    let adapterFault;
    const handler = createOwnershipHandler({ url, anonKey: 'local-public', serviceKey: 'local-service',
      request: async (endpoint, { headers, body }) => {
        try {
          const path = new URL(endpoint).pathname;
          if (path === '/auth/v1/user') {
            const id = [a, b].find(account => headers.authorization === `Bearer ${bearer(account)}`);
            return id ? Response.json({ id, role: 'authenticated', app_metadata: { provider: 'google', providers: ['google'] },
              identities: [{ provider: 'google' }] }) : Response.json({}, { status: 401 });
          }
          assert.equal(headers.authorization, 'Bearer local-service');
          const name = path.split('/').at(-1);
          const keys = rpcs[name];
          assert.ok(keys, `Unknown RPC: ${name}`);
          const params = JSON.parse(body);
          assert.ok(Object.keys(params).every(key => keys.includes(key)), 'Unexpected RPC argument');
          if (name === 'cq4_ack_commit' && beforeCommit) {
            const mutate = beforeCommit; beforeCommit = undefined;
            await mutate();
          }
          return Response.json(await as('service_role', null, `select public.${name}(${keys.map((_, i) => `$${i + 1}`).join(',')}) as result`,
            ...keys.map(key => params[key] ?? null)));
        } catch (error) {
          adapterFault = error;
          throw error;
        }
      },
    });
    const send = async (owner, data, status = 200) => {
      const res = await handler(new Request(url, { method: 'POST', headers: { authorization: `Bearer ${bearer(owner)}` }, body: JSON.stringify(data) }));
      if (adapterFault) throw adapterFault;
      const result = await res.json();
      assert.equal(res.status, status, `${data.op}: ${JSON.stringify(result)}`);
      return result;
    };
    const begin = async (device, owner, generation) => {
      const { challenge } = await send(owner, { op: 'cq3_begin', generation, public_key: device.public_key });
      assert.equal(challenge.length, 176);
      return async cap => ({ op: 'cq3_finish', public_key: device.public_key,
        proof: challenge + await device.sign(bytes(challenge + (cap ?? ''))) + (cap ?? '') });
    };
    const renew = owner => sql(`update public.cq3_challenges set expires_at=now() where owner_id=$1`, owner);
    const claim = async (device, owner, cap, generation = 1) => (await send(owner, await (await begin(device, owner, generation))(cap))).tag_id;
    const context = (owner, tag) => as('authenticated', owner, 'select public.cq4_context($1) as result', tag);
    const ack = (owner, tag, value, status) => send(owner, { op: 'cq4_ack', tag_id: tag, ack: value }, status);
    await run({ sql, one, as, send, begin, renew, claim, context, ack, interceptCommit: fn => { beforeCommit = fn; } });
  } finally { await db.close(); }
}

test('CQ4 binds signed capability to account and generation; reset archives instead of reusing the row', () => fixture(async f => {
  const device = await board();
  const cap = '12'.repeat(16);
  const makeProof = await f.begin(device, a, 1);
  const proof = await makeProof(cap);
  await f.send(a, { ...proof, proof: proof.proof + '\n' }, 400);
  const tag = (await f.send(a, proof)).tag_id;
  assert.deepEqual(await f.send(a, proof), { step: 'linked', tag_id: tag });
  assert.equal(await f.claim(device, a, cap), tag); // Same generation, different valid challenge.
  assert.deepEqual(await f.send(b, proof, 403), { error: 'invalid_proof' });
  assert.deepEqual(await f.send(b, { op: 'cq3_begin', public_key: device.public_key, generation: 1 }, 409), { error: 'claim_conflict' });
  assert.equal(await f.one('select count(*)::int as result from public.cq_tags'), 1);
  const original = await f.context(a, tag);
  assert.deepEqual(original, { ble_id: expectedId(device, 1), token: cap,
    config: '01000000' + zeros + '00000001', members: [], desired_version: 1 });
  assert.deepEqual(await f.as('authenticated', a, `select jsonb_build_array(ble_id,tx_power,claim_protocol) as result from public.cq_tags where id=$1`, tag),
    [original.ble_id, 1, 3]);
  assert.equal(await f.as('authenticated', b, 'select ble_id as result from public.cq_tags where id=$1', tag), undefined);
  for (const role of ['authenticated', 'anon']) {
    await assert.rejects(f.as(role, b, 'select public.cq4_context($1) as result', tag), { code: '42501' });
    await assert.rejects(f.as(role, a, 'select public.cq4_ack_snapshot($1,$2) as result', a, tag), { code: '42501' });
    await assert.rejects(f.as(role, a, 'select public.cq4_ack_commit($1,$2,1,$3) as result', a, tag, original.config), { code: '42501' });
  }
  await assert.rejects(f.as('authenticated', a, 'select cap as result from cq4_private.capabilities'), { code: '42501' });
  await assert.rejects(f.as('service_role', null, 'select cap as result from cq4_private.capabilities'), { code: '42501' });
  const sameGen = await f.begin(device, a, 1);
  assert.deepEqual(await f.send(a, await sameGen('34'.repeat(16)), 409), { error: 'claim_conflict' });
  await f.renew(a);
  const peer = await f.claim(await board(), a, '78'.repeat(16));
  const freshProof = await f.begin(device, a, 2);
  const secondCap = '56'.repeat(16);
  const second = await freshProof(secondCap);
  await f.send(a, await freshProof(undefined), 409); // A valid legacy signature cannot downgrade a CQ4 device.
  await f.send(a, await freshProof(zeros), 403);
  await f.send(a, { ...second, proof: second.proof.slice(0, -2) + '57' }, 403);
  await f.send(a, await freshProof(cap), 409); // An ACK cannot move to a new generation using the old capability.
  const group = await f.one(`insert into public.cq_groups(owner_id,name,enabled) values($1,'Nhóm cũ',true) returning id as result`, a);
  await f.as('authenticated', a, 'select public.cq_edit_tag($1,$2,$3)', tag, 'Tên cũ', group);
  await f.as('authenticated', a, 'select public.cq_edit_tag($1,$2,$3)', peer, 'Thẻ còn lại', group);
  const peerOld = await f.context(a, peer);
  assert.notEqual(peerOld.config.slice(8,40), zeros);
  await f.sql(`insert into public.cq_observations values($1,$2,$3,now(),'seen',gen_random_uuid())`, a, tag, peer);
  const originalAck = await makeAck(device, original);
  const reset = (await f.send(a, second)).tag_id;
  assert.notEqual(reset, tag);
  assert.equal((await f.context(a, reset)).ble_id, expectedId(device, 2));
  assert.notEqual(expectedId(device, 1), expectedId(device, 2));
  assert.equal(await f.one(`select g.is_default as result from public.cq_tags t join public.cq_groups g on g.id=t.group_id where t.id=$1`, reset), true);
  assert.equal(await f.one(`select revoked_at is not null and group_id=$2 and name='Tên cũ' and owner_id=$3 as result from public.cq_tags where id=$1`, tag, group, a), true);
  assert.equal(await f.as('authenticated', a, 'select tag_id as result from public.cq_observations where tag_id=$1', tag), tag);
  assert.equal((await f.context(a, peer)).desired_version, peerOld.desired_version + 1);
  assert.equal((await f.context(a, peer)).config.slice(8,40), zeros);
  await assert.rejects(f.context(a, tag), { code: '42501' });
  await f.send(a, proof, 409);
  await f.ack(a, tag, originalAck, 403);
  assert.deepEqual(await f.ack(a, reset, originalAck, 403), { error: 'invalid_proof' });
  const transferred = await f.claim(device, b, '9a'.repeat(16), 3);
  assert.notEqual(transferred, reset);
  await assert.rejects(f.context(a, reset), { code: '42501' });
  await assert.rejects(f.context(a, transferred), { code: '42501' });
  assert.equal((await f.context(b, transferred)).ble_id, expectedId(device, 3));
  const remove = { op: 'cq3_remove', tag_id: transferred };
  await f.send(a, remove, 403);
  assert.deepEqual(await f.send(b, remove), { step: 'removed' });
  await assert.rejects(f.context(b, transferred), { code: '42501' });
}));

test('CQ4 snapshots use only runtime roster, rotate shared keys, and reject stale ACKs at commit', () => fixture(async f => {
  const first = await board(), second = await board();
  const tag = await f.claim(first, a, '20'.repeat(16));
  const peer = await f.claim(second, a, '30'.repeat(16));
  const legacy = await f.claim(await board(), a, undefined);
  const group = await f.one(`insert into public.cq_groups(owner_id,name,enabled) values($1,'Nhóm',true) returning id as result`, a);
  const fallback = await f.one(`select id as result from public.cq_groups where owner_id=$1 and is_default`, a);
  const move = (id, dst) => f.as('authenticated', a, 'select public.cq_edit_tag($1,$2,$3)', id, 'Thẻ', dst);
  const power = (owner, id, level) => f.as('authenticated', owner, 'select public.cq4_set_power($1,$2)', id, level);
  const toggle = enabled => f.as('authenticated', a, `with changed as (update public.cq_groups set enabled=$1 where id=$2 returning id) select id as result from changed`, enabled, group);
  const state = id => f.one('select applied_version::integer as result from public.cq_tags where id=$1', id);
  const key = ctx => ctx.config.slice(8, 40);
  await move(tag, group);
  await move(legacy, group);
  const single = await f.context(a, tag);
  assert.equal(single.config.slice(8), zeros + '00000001');
  assert.deepEqual(single.members, [{ id: tag, slot: 0 }]);
  await assert.rejects(f.context(a, legacy), { code: '42501' });
  await assert.rejects(power(b, tag, 2), { code: '42501' });
  await assert.rejects(power(a, legacy, 0), { code: '42501' });
  await assert.rejects(power(a, tag, 3), { code: '22023' });
  await move(peer, group);
  const start = await f.context(a, tag);
  const other = await f.context(a, peer);
  assert.equal(start.desired_version, single.desired_version + 1);
  assert.equal(key(start), key(other));
  assert.notEqual(key(start), zeros);
  // The internal verification RPC need not disclose the roster or public display fields.
  assert.deepEqual(Object.keys(await f.as('service_role', null, 'select public.cq4_ack_snapshot($1,$2) as result', a, tag)).sort(),
    ['config', 'desired_version', 'public_key', 'token']);
  const roster = [tag, peer].sort().map((id, slot) => ({ id, slot }));
  assert.deepEqual(start.members, roster);
  assert.deepEqual(other.members, roster);
  for (const [id, ctx] of [[tag, start], [peer, other]]) {
    assert.equal(ctx.config.length, 48);
    assert.equal(bytes(ctx.config).readUInt32LE(0), ctx.desired_version);
    assert.equal(bytes(ctx.config).readUInt16LE(20), 3);
    assert.equal(bytes(ctx.config)[22], roster.find(item => item.id === id).slot);
  }
  const oldAck = await makeAck(first, start);
  await f.ack(a, tag, oldAck + '\n', 400);
  await f.ack(b, tag, oldAck, 403);
  assert.deepEqual(await f.ack(a, tag, await makeAck(second, start), 403), { error: 'invalid_proof' });
  assert.deepEqual(await f.ack(a, tag, await makeAck(first, start, other.token), 403), { error: 'invalid_proof' });
  assert.equal(await state(tag), null);
  const receipt = { step: 'applied', version: start.desired_version };
  assert.deepEqual(await f.ack(a, tag, oldAck), receipt);
  assert.deepEqual(await f.ack(a, tag, oldAck), receipt);
  assert.equal(await state(tag), start.desired_version);
  await power(a, tag, 2);
  const high = await f.context(a, tag);
  assert.equal(high.desired_version, start.desired_version + 1);
  assert.equal(key(high), key(start));
  assert.equal(bytes(high.config)[23], 2);
  assert.deepEqual(await f.context(a, peer), other);
  await power(a, tag, 2);
  assert.deepEqual(await f.context(a, tag), high);
  assert.deepEqual(await f.ack(a, tag, oldAck, 409), { error: 'stale_config' });
  f.interceptCommit(() => toggle(false));
  assert.deepEqual(await f.ack(a, tag, await makeAck(first, high), 409), { error: 'stale_config' });
  assert.equal(await state(tag), start.desired_version);
  const disabled = await f.context(a, tag);
  assert.equal(disabled.config.slice(8), zeros + '00000002');
  assert.deepEqual(disabled.members, []);
  await toggle(true);
  const enabled = await f.context(a, tag);
  assert.notEqual(key(enabled), key(start));
  assert.equal(key(enabled), key(await f.context(a, peer)));
  await move(peer, fallback);
  assert.equal(key(await f.context(a, tag)), zeros);
  await move(peer, group);
  const rejoined = await f.context(a, tag);
  assert.notEqual(key(rejoined), key(enabled));
  assert.deepEqual(rejoined.members, roster);
  await move(legacy, fallback);
  const rotated = await f.context(a, tag);
  assert.deepEqual(rotated.members, roster);
  assert.notEqual(key(rotated), key(rejoined));
  assert.equal(rotated.desired_version, rejoined.desired_version + 1);
  assert.deepEqual(await f.ack(a, tag, await makeAck(first, rotated)), { step: 'applied', version: rotated.desired_version });
  assert.equal(await state(tag), rotated.desired_version);
  await f.sql(`update public.cq_devices set disabled_at=clock_timestamp() where public_key=decode($1,'hex')`, second.public_key);
  await assert.rejects(f.context(a, peer), { code: '42501' });
  const retired = await f.context(a, tag);
  assert.equal(retired.desired_version, rotated.desired_version + 1);
  assert.equal(key(retired), zeros);
  assert.deepEqual(retired.members, [{ id: tag, slot: 0 }]);
  await f.as('authenticated', a, 'select public.cq_delete_group($1)', group);
  const afterDelete = await f.context(a, tag);
  assert.deepEqual(afterDelete.members, []);
  assert.equal(afterDelete.desired_version, retired.desired_version + 1);
  assert.equal(afterDelete.config.slice(8), zeros + '00000002');
  const unsignedVersion = 0x80010203;
  await f.sql('update public.cq_tags set desired_version=$2 where id=$1', tag, unsignedVersion);
  const wide = await f.context(a, tag);
  assert.equal(wide.config.slice(0, 8), '03020180');
  assert.deepEqual(await f.ack(a, tag, await makeAck(first, wide)), { step: 'applied', version: unsignedVersion });
}));
