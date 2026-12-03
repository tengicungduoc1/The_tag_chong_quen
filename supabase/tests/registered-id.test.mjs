import assert from 'node:assert/strict';
import { readFile, readdir } from 'node:fs/promises';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { test } from 'node:test';

const dir = process.env.CQ_PGLITE_DIR;
const { PGlite } = dir ? await import(pathToFileURL(join(dir, 'dist', 'index.js'))) : await import('@electric-sql/pglite');
const a = 'b1000000-0000-4000-8000-000000000001';
const b = 'b1000000-0000-4000-8000-000000000002';
const code = 'CQ-0011223344556677';

test('Quản trị đăng ký ID một lần; chủ chỉ đọc và gỡ thẻ của mình, không mất lịch sử', async () => {
  const db = new PGlite();
  try {
    await db.exec(`create role anon; create role authenticated; create role service_role;
      create schema auth; create table auth.users (id uuid primary key);
      create function auth.uid() returns uuid language sql stable as
      $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
      grant usage on schema auth to anon,authenticated,service_role;`);
    const dir = new URL('../migrations/', import.meta.url);
    const migrations = (await readdir(dir)).filter(n => n.endsWith('.sql')).sort();
    const registeredMigration = migrations.indexOf('202611300008_registered_tag_id.sql');
    assert.ok(registeredMigration >= 0);
    for (const name of migrations.slice(0, registeredMigration)) await db.exec(await readFile(new URL(name, dir), 'utf8'));
    await db.query('insert into auth.users values ($1),($2)', [a,b]);
    const { rows: legacy } = await db.query(`insert into public.cq_tags(owner_id,group_id,name,claim_protocol)
      select owner_id,id,'Thẻ cũ',3 from public.cq_groups where owner_id=$1 returning id`, [a]);
    await db.exec(await readFile(new URL(migrations[registeredMigration], dir), 'utf8'));
    const register = (owner, device = code) => db.query('select public.cq_register_tag_id($1,$2) as id', [owner, device]);
    const { rows: [registered] } = await register(a, '  cq-0011223344556677 ');
    const id = registered.id;
    assert.deepEqual((await register(a)).rows, [{ id }]);
    await assert.rejects(register(b), { code: '23505' });
    await assert.rejects(register(a, 'invalid'), { code: '22023' });
    const { rows: [row] } = await db.query(`select t.claim_protocol,t.applied_version,g.is_default
      from public.cq_tags t join public.cq_groups g on g.id=t.group_id where t.id=$1`, [id]);
    assert.deepEqual(row, { claim_protocol: null, applied_version: null, is_default: true });
    await db.query(`insert into public.cq_observations values ($1,$2,$3,now(),'seen',gen_random_uuid())`, [a,id,legacy[0].id]);
    for (const name of migrations.slice(registeredMigration + 1)) await db.exec(await readFile(new URL(name, dir), 'utf8'));
    const as = async (role, owner) => {
      await db.exec(`reset role; set role ${role}`);
      await db.query(`select set_config('request.jwt.claim.sub',$1,false)`, [owner]);
    };
    await as('authenticated', b);
    await assert.rejects(register(b), { code: '42501' });
    assert.deepEqual((await db.query('select id from public.cq_tags')).rows, []);
    const remove = id => db.query('select public.cq_remove_registered_tag($1) as removed', [id]);
    assert.deepEqual((await remove(id)).rows, [{ removed: false }]);
    await as('authenticated', a);
    assert.deepEqual((await remove(legacy[0].id)).rows, [{ removed: false }]);
    assert.deepEqual((await remove(id)).rows, [{ removed: true }]);
    assert.deepEqual((await remove(id)).rows, [{ removed: true }]);
    assert.deepEqual((await db.query('select tag_id from public.cq_observations')).rows, [{ tag_id: id }]);
    assert.deepEqual((await db.query('select claim_protocol from public.cq_tags where revoked_at is null')).rows, [{ claim_protocol: 3 }]);
    await db.exec('reset role');
    await assert.rejects(register(a), { code: '23505' });
  } finally { await db.close(); }
});
