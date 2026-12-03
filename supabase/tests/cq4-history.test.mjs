import assert from 'node:assert/strict';
import { readFile, readdir } from 'node:fs/promises';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { test } from 'node:test';
import { createOwnershipHandler } from '../functions/cq-ownership/ownership.mjs';

const pglite = process.env.CQ_PGLITE_DIR;
const { PGlite } = pglite ? await import(pathToFileURL(join(pglite, 'dist', 'index.js'))) : await import('@electric-sql/pglite');
const owner = 'c4600000-0000-4000-8000-000000000001';
const other = 'c4600000-0000-4000-8000-000000000002';
const url = 'https://local.invalid';
const ecdsa = { name: 'ECDSA', hash: 'SHA-256' };
const generation = 0x01020304, boot = 0x80000123, seq = 0xf0000112, version = 0x80010203, uptime = 0x90403020;
const bearer = id => 'Bearer e30.' + Buffer.from(JSON.stringify({ iss: `${url}/auth/v1`, sub: id,
  role: 'authenticated', amr: [{ method: 'oidc' }] })).toString('base64url') + '.test';

async function board() {
  const keys = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
  return {
    key: Buffer.from(await crypto.subtle.exportKey('raw', keys.publicKey)).toString('hex'),
    sign: async body => Buffer.from(await crypto.subtle.sign(ecdsa, keys.privateKey, body)).toString('hex'),
  };
}

async function signReport(device, { epoch = generation, start = boot, event = seq, config = version, elapsed = uptime, mask = 3, missing }) {
  const body = Buffer.alloc(28);
  body.write('CQR1');
  body.writeUInt32BE(epoch, 4);
  body.writeUInt32LE(start, 8);
  body.writeUInt32LE(event, 12);
  body.writeUInt32LE(config, 16);
  body.writeUInt32LE(elapsed, 20);
  body.writeUInt16LE(mask, 24);
  body.writeUInt16LE(missing, 26);
  return body.toString('hex') + await device.sign(body);
}

const rpcArgs = {
  cq3_claim: ['p_op','p_owner','p_public_key','p_generation','p_body','p_tag_id'],
  cq4_claim: ['p_op','p_owner','p_public_key','p_generation','p_body','p_cap'],
  cq4_ack_snapshot: ['p_owner','p_tag_id'],
  cq4_ack_commit: ['p_owner','p_tag_id','p_version','p_config'],
  cq4_history_key: ['p_owner','p_tag_id'],
  cq4_history_commit: ['p_owner','p_tag_id','p_public_key','p_report'],
};

test('CQ4 signed history: real handler, WebCrypto and migration chain in PGlite', async t => {
  const db = new PGlite();
  t.after(() => db.close());
  await db.exec(`create role anon; create role authenticated; create role service_role;
    create schema auth; create table auth.users(id uuid primary key);
    create function auth.uid() returns uuid language sql stable as
    $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
    grant usage on schema auth to anon,authenticated,service_role;`);
  const migrations = new URL('../migrations/', import.meta.url);
  for (const name of (await readdir(migrations)).filter(n => n.endsWith('.sql')).sort()) {
    await db.exec(await readFile(new URL(name, migrations), 'utf8'));
  }
  const one = async (query, ...args) => (await db.query(query, args)).rows[0]?.result;
  const as = (role, account, query, ...args) => db.transaction(async tx => {
    await tx.exec(`set local role ${role}`);
    await tx.query(`select set_config('request.jwt.claim.sub',$1,true)`, [account ?? '']);
    return (await tx.query(query, args)).rows[0]?.result;
  });
  await one('insert into auth.users values ($1),($2)', owner, other);

  // Only Auth and HTTP transport are substituted. SQL runs under the granted role.
  let beforeCommit, adapterFault;
  const handler = createOwnershipHandler({ url, anonKey: 'local-public', serviceKey: 'local-service',
    request: async (endpoint, { headers, body }) => {
      try {
        const path = new URL(endpoint).pathname;
        if (path === '/auth/v1/user') {
          const id = [owner, other].find(account => headers.authorization === bearer(account));
          return id ? Response.json({ id, role: 'authenticated', app_metadata: { provider: 'google', providers: ['google'] },
            identities: [{ provider: 'google' }] }) : new Response(null, { status: 401 });
        }
        assert.equal(headers.authorization, 'Bearer local-service');
        const name = path.split('/').at(-1), keys = rpcArgs[name], params = JSON.parse(body);
        assert.ok(keys && Object.keys(params).every(k => keys.includes(k)), `Unexpected RPC: ${name}`);
        if (name === 'cq4_history_commit' && beforeCommit) {
          const mutate = beforeCommit;
          beforeCommit = undefined;
          await mutate();
        }
        return Response.json(await as('service_role', null,
          `select public.${name}(${keys.map((key, i) => `${key} => $${i + 1}`).join(',')}) as result`,
          ...keys.map(key => params[key] ?? null)));
      } catch (error) {
        adapterFault = error;
        throw error;
      }
    },
  });
  const send = async (data, status = 200, account = owner) => {
    const res = await handler(new Request(url, { method: 'POST', headers: account ? { authorization: bearer(account) } : {}, body: JSON.stringify(data) }));
    if (adapterFault) throw adapterFault;
    const result = await res.json();
    assert.equal(res.status, status, `${data.op}: ${JSON.stringify(result)}`);
    return result;
  };
  const claim = async (device, cap, epoch = generation) => {
    const { challenge } = await send({ op: 'cq3_begin', generation: epoch, public_key: device.key });
    const proof = challenge + await device.sign(Buffer.from(challenge + cap, 'hex')) + cap;
    return (await send({ op: 'cq3_finish', public_key: device.key, proof })).tag_id;
  };
  const context = id => as('authenticated', owner, 'select public.cq4_context($1) as result', id);
  const ack = async (device, id, ctx) => send({ op: 'cq4_ack', tag_id: id, ack:
    ctx.config.slice(0, 8) + await device.sign(Buffer.concat([Buffer.from('cq4-ack-v1'), Buffer.from(ctx.token + ctx.config, 'hex')])) });
  const move = (id, group) => as('authenticated', owner, 'select public.cq_edit_tag($1,$2,$3)', id, 'Thẻ', group);
  const group = await one(`insert into public.cq_groups(owner_id,name,enabled) values($1,'Nhóm',true) returning id as result`, owner);
  const fallback = await one('select id as result from public.cq_groups where owner_id=$1 and is_default', owner);
  const first = await board(), second = await board();
  const observer = await claim(first, '11'.repeat(16)), peer = await claim(second, '22'.repeat(16));
  const replacement = await claim(await board(), '33'.repeat(16));
  await move(observer, group);
  await move(peer, group);
  await one('update public.cq_tags set desired_version=$2 where id=$1', observer, version);
  const ctx = await context(observer), bits = (ctx, id) => 1 << ctx.members.find(m => m.id === id).slot;
  const peerBit = bits(ctx, peer), selfBit = bits(ctx, observer);
  await ack(first, observer, ctx);
  await one(`insert into public.cq_observations values($1,$2,$3,'2020-01-01T00:00:00Z','seen',gen_random_uuid())`, owner, peer, observer);

  const report = await signReport(first, { missing: peerBit });
  const input = { op: 'cq4_history', tag_id: observer, report };
  const before = await one('select clock_timestamp()::text as result');
  const receipt = await send({ ...input, owner_id: other, received_at: '1999-01-01T00:00:00Z' });
  const lookup = 'select to_jsonb(h) as result from public.cq4_history h where observer_id=$1 and boot=$2 and seq=$3';
  const recorded = () => one(lookup, observer, boot, seq);
  const count = () => one('select count(*)::int as result from public.cq4_history');
  assert.equal(receipt.step, 'recorded');
  assert.equal(await one(`select received_at=$1::timestamptz and received_at >= $2::timestamptz and received_at <= clock_timestamp() as result
    from public.cq4_history`, receipt.received_at, before), true);
  const saved = await recorded();
  assert.deepEqual(saved, { owner_id: owner, observer_id: observer, boot, seq, generation, config_version: version, uptime_ms: uptime,
    membership_mask: 3, missing_mask: peerBit, members: ctx.members, report, received_at: receipt.received_at });

  await t.test('retry preserves first receipt and stored evidence; conflicting body does not overwrite it', async () => {
    assert.deepEqual(await Promise.all([send(input), send(input)]), [receipt, receipt]);
    assert.deepEqual(await send({ ...input, report: await signReport(first, { missing: peerBit }) }), receipt);
    assert.deepEqual(await send({ ...input, report: await signReport(first, { missing: 0 }) }, 409), { error: 'report_conflict' });
    assert.equal(await count(), 1);
    assert.deepEqual(await recorded(), saved);
  });

  await t.test('rejects malformed, altered, wrong-key, wrong-owner and impossible signed reports', async () => {
    assert.deepEqual(await send(input, 401, null), { error: 'unauthenticated' });
    assert.deepEqual(await send(input, 403, other), { error: 'not_found' });
    assert.deepEqual(await send({ ...input, tag_id: peer }, 403), { error: 'invalid_proof' });
    for (const report of [input.report + '\n', input.report.toUpperCase(), '00' + input.report.slice(2), input.report.slice(2)]) {
      assert.deepEqual(await send({ ...input, report }, 400), { error: 'invalid_request' });
    }
    const badSig = Buffer.from(report, 'hex');
    badSig[28] ^= 1;
    assert.deepEqual(await send({ ...input, report: badSig.toString('hex') }, 403), { error: 'invalid_proof' });
    const badBody = Buffer.from(report, 'hex');
    badBody[20] ^= 1;
    assert.deepEqual(await send({ ...input, report: badBody.toString('hex') }, 403), { error: 'invalid_proof' });
    for (const fields of [{ mask: 1, missing: 0 }, { missing: 4 }, { missing: selfBit }]) {
      assert.deepEqual(await send({ ...input, report: await signReport(first, { event: seq + 1, ...fields }) }, 403), { error: 'invalid_proof' });
    }
    assert.deepEqual(await send({ ...input, report: await signReport(first, { epoch: generation - 1, missing: peerBit }) }, 409), { error: 'stale_generation' });
    assert.equal(await count(), 1);
  });

  await t.test('owner-only feed; client cannot write or call verification RPCs', async () => {
    assert.deepEqual(await as('authenticated', owner, lookup, observer, boot, seq), saved);
    assert.equal(await as('authenticated', other, lookup, observer, boot, seq), undefined);
    assert.equal(await as('authenticated', null, lookup, observer, boot, seq), undefined);
    await assert.rejects(as('anon', null, lookup, observer, boot, seq), { code: '42501' });
    for (const role of ['anon', 'authenticated', 'service_role']) {
      await assert.rejects(as(role, owner, `insert into public.cq4_history select * from public.cq4_history`), { code: '42501' });
      await assert.rejects(as(role, owner, 'delete from public.cq4_history'), { code: '42501' });
    }
    for (const role of ['anon', 'authenticated']) {
      await assert.rejects(as(role, owner, 'select public.cq4_history_key($1,$2)', owner, observer), { code: '42501' });
      await assert.rejects(as(role, owner, 'select public.cq4_history_commit($1,$2,$3,$4)', owner, observer, first.key, report), { code: '42501' });
    }
    assert.equal(await as('authenticated', owner, `select count(*)::int as result from public.cq_observations
      where state='seen' and observed_at='2020-01-01T00:00:00Z'`), 1);
  });

  await t.test('delayed event uses its verified old roster; unapplied version cannot substitute a roster', async () => {
    beforeCommit = async () => { await move(peer, fallback); await move(replacement, group); };
    const queued = { ...input, report: await signReport(first, { event: seq + 1, missing: peerBit }) };
    const delayed = await send(queued);
    assert.equal(delayed.step, 'recorded');
    assert.deepEqual(await one('select members as result from public.cq4_history where seq=$1', seq + 1), ctx.members);
    assert.deepEqual(await send(input), receipt);
    const latest = await context(observer), next = { ...input, report: await signReport(first, {
      event: seq + 2, config: latest.desired_version, missing: bits(latest, replacement),
    }) };
    assert.deepEqual(await send(next, 409), { error: 'stale_config' });
    await ack(first, observer, latest);
    assert.deepEqual(await send(queued), delayed);
    await send(next);
    assert.deepEqual(await one('select members as result from public.cq4_history where seq=$1', seq + 2), latest.members);
    assert.deepEqual(await recorded(), saved);
    // Arrival order need not match the signed sequence. Gaps are not interpolated.
    await send({ ...input, report: await signReport(first, { event: seq - 1, config: latest.desired_version, missing: 0 }) });
    assert.equal(await count(), 4);
  });

  await t.test('rechecks revocation inside SQL commit and denies retry after removal', async () => {
    const latest = await context(observer);
    beforeCommit = () => send({ op: 'cq3_remove', tag_id: observer });
    const next = await signReport(first, { event: seq + 3, config: latest.desired_version, missing: 0 });
    assert.deepEqual(await send({ ...input, report: next }, 403), { error: 'not_found' });
    assert.deepEqual(await send(input, 403), { error: 'not_found' });
    const fresh = await claim(first, '44'.repeat(16), generation + 1);
    assert.notEqual(fresh, observer);
    assert.deepEqual(await send({ ...input, tag_id: fresh }, 409), { error: 'stale_generation' });
    assert.deepEqual(await as('authenticated', owner, lookup, observer, boot, seq), saved);
    assert.equal(await count(), 4);
  });
});
