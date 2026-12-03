import assert from 'node:assert/strict';
import { readFile, readdir } from 'node:fs/promises';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { test } from 'node:test';
import { createOwnershipHandler } from '../functions/cq-ownership/ownership.mjs';

const dir = process.env.CQ_PGLITE_DIR;
const { PGlite } = dir ? await import(pathToFileURL(join(dir, 'dist', 'index.js'))) : await import('@electric-sql/pglite');
const first = 'b1000000-0000-4000-8000-000000000001';
const other = 'b1000000-0000-4000-8000-000000000002';
const url = 'https://local.invalid';
const hex = v => Buffer.from(v).toString('hex');
const algorithm = { name: 'ECDSA', namedCurve: 'P-256' };
const signing = { name: 'ECDSA', hash: 'SHA-256' };

test('Ghép CQ3 không cần khóa máy chủ: xác minh, thử lại, ngăn giành thẻ và giữ lịch sử', async () => {
  const db = new PGlite();
  try {
    await db.exec(`create role anon; create role authenticated; create role service_role;
      create schema auth; create table auth.users (id uuid primary key);
      create function auth.uid() returns uuid language sql stable as
      $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
      grant usage on schema auth to anon,authenticated,service_role;`);
    const migrations = new URL('../migrations/', import.meta.url);
    for (const name of (await readdir(migrations)).filter(n => n.endsWith('.sql')).sort()) {
      await db.exec(await readFile(new URL(name, migrations), 'utf8'));
    }
    await db.query('insert into auth.users values ($1),($2)', [first, other]);
    const board = await crypto.subtle.generateKey(algorithm, true, ['sign', 'verify']);
    const public_key = hex(await crypto.subtle.exportKey('raw', board.publicKey));
    const device = hex(await crypto.subtle.digest('SHA-256', Buffer.from(public_key, 'hex')));
    let writes = 0;
    const bearer = id => 'e30.' + Buffer.from(JSON.stringify({ iss: `${url}/auth/v1`, sub: id,
      role: 'authenticated', amr: [{ method: 'oidc' }] })).toString('base64url') + '.test';
    const handler = createOwnershipHandler({ url, anonKey: 'public-test', serviceKey: 'service-test', request: async (endpoint, opts) => {
      const path = new URL(endpoint).pathname;
      if (path === '/auth/v1/user') {
        const id = [first, other].find(id => opts.headers.authorization === `Bearer ${bearer(id)}`);
        return id ? Response.json({ id, role: 'authenticated', app_metadata: { provider: 'google', providers: ['google'] },
          identities: [{ provider: 'google' }] }) : Response.json({}, { status: 401 });
      }
      assert.equal(opts.headers.authorization, 'Bearer service-test');
      assert.equal(path, '/rest/v1/rpc/cq3_claim');
      ++writes;
      const args = JSON.parse(opts.body);
      await db.exec('set role service_role');
      try {
        const { rows } = await db.query('select public.cq3_claim($1,$2,$3,$4,$5,$6) as result',
          [args.p_op, args.p_owner, args.p_public_key ?? null, args.p_generation ?? null,
           args.p_body ?? null, args.p_tag_id ?? null]);
        return Response.json(rows[0].result);
      } finally {
        await db.exec('reset role');
      }
    } });
    const send = async (id, body, status) => {
      const res = await handler(new Request(url, { method: 'POST',
        headers: { authorization: `Bearer ${bearer(id)}` }, body: JSON.stringify(body) }));
      const result = await res.json();
      assert.equal(res.status, status, `${body.op}: ${JSON.stringify(result)}`);
      return result;
    };
    const begin = async (id, generation) => {
      const { step, challenge } = await send(id, { op: 'cq3_begin', public_key, generation }, 200);
      assert.equal(step, 'challenge');
      const payload = Buffer.from(challenge, 'hex');
      assert.equal(payload.length, 88);
      assert.equal(payload.subarray(0, 4).toString('hex'), '43513301');
      assert.equal(hex(payload.subarray(4, 36)), device);
      assert.equal(payload.readUInt32BE(36), generation);
      assert.equal(hex(payload.subarray(40, 56)), id.replaceAll('-', ''));
      return { op: 'cq3_finish', public_key, proof: challenge + hex(await crypto.subtle.sign(signing, board.privateKey, payload)) };
    };

    const proof = await begin(first, 1);
    const before = writes;
    await send(other, proof, 403);
    await send(first, { ...proof, proof: proof.proof.slice(0, -2) + (proof.proof.endsWith('00') ? '01' : '00') }, 403);
    assert.equal(writes, before);
    const { tag_id: tag, step } = await send(first, proof, 200);
    assert.equal(step, 'linked');
    await db.query('update public.cq_tags set name=$1 where id=$2', ['Ví thật', tag]);
    const again = await send(first, proof, 200); // Response lost after commit.
    assert.equal(again.tag_id, tag);
    assert.equal((await db.query('select count(*)::int as n from public.cq_tags')).rows[0].n, 1);
    assert.equal((await db.query('select name from public.cq_tags where id=$1', [tag])).rows[0].name, 'Ví thật');
    await send(other, { op: 'cq3_begin', public_key, generation: 1 }, 409);
    await db.query('update public.cq_tags set applied_version=desired_version where id=$1', [tag]);
    const afterReset = await send(first, await begin(first, 2), 200);
    assert.equal(afterReset.tag_id, tag);
    const resetTag = (await db.query('select name,desired_version::int,applied_version from public.cq_tags where id=$1', [tag])).rows[0];
    assert.deepEqual(resetTag, { name: 'Ví thật', desired_version: 2, applied_version: null });
    const transferred = await send(other, await begin(other, 3), 200);
    assert.notEqual(transferred.tag_id, tag);
    await send(first, proof, 409);
    const history = await db.query('select owner_id,revoked_at from public.cq_tags where id=$1', [tag]);
    assert.equal(history.rows[0].owner_id, first);
    assert.ok(history.rows[0].revoked_at);
    assert.equal((await send(other, { op: 'cq3_remove', tag_id: transferred.tag_id }, 200)).step, 'removed');
    await send(other, { op: 'cq3_begin', public_key, generation: 3 }, 409);
    const permissions = await db.query(`select has_function_privilege('authenticated','public.cq3_claim(text,uuid,text,integer,text,uuid)','EXECUTE') as allowed`);
    assert.equal(permissions.rows[0].allowed, false);
  } finally {
    await db.close();
  }
});
