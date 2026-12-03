import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readFile, readdir } from 'node:fs/promises';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const dir = process.env.CQ_PGLITE_DIR;
const { PGlite } = dir ? await import(pathToFileURL(join(dir, 'dist', 'index.js'))) : await import('@electric-sql/pglite');
const files = new URL('../migrations/', import.meta.url);
const { updateSql, edgeSource } = await import('../prepare-cq3.mjs').catch(e => {
  if (e.code !== 'ERR_MODULE_NOT_FOUND') throw e;
  return {};
});

test('Bản cập nhật CQ3 giữ dữ liệu, chạy lại được và chặn schema thiếu', async () => {
  assert.equal(typeof updateSql, 'function', 'Chưa có gói cập nhật CQ3');
  const sql = await updateSql();
  assert.doesNotMatch(await edgeSource(), /^import\s/m);
  const db = new PGlite();
  try {
    await db.exec(`create role anon; create role authenticated; create role service_role;
      create schema auth; create table auth.users (id uuid primary key);
      create function auth.uid() returns uuid language sql stable as $$ select null::uuid $$;`);
    const migrations = (await readdir(files)).filter(f => f.endsWith('.sql')).sort();
    for (const name of migrations.slice(0,3)) await db.exec(await readFile(new URL(name,files),'utf8'));
    await assert.rejects(db.exec(sql), /migration 004/i);
    await db.exec('rollback');
    await db.exec(await readFile(new URL(migrations[3],files),'utf8'));
    await db.exec(`insert into auth.users values ('c0000000-0000-4000-8000-000000000001');
      insert into public.cq_tags(owner_id,group_id,name) select owner_id,id,'Ví da' from public.cq_groups;`);
    await db.exec(sql);
    await db.exec(`update public.cq_tags set icon='wallet',color='blue', desired_version=8;`);
    await db.exec(sql);
    assert.deepEqual((await db.query('select name,icon,color,desired_version,claim_protocol from public.cq_tags')).rows,
      [{ name:'Ví da', icon:'wallet', color:'blue', desired_version:8, claim_protocol:2 }]);
    const { rows } = await db.query(`select has_function_privilege('authenticated','public.cq3_claim(text,uuid,text,integer,text,uuid)','execute') as allowed`);
    assert.equal(rows[0].allowed,false);
  } finally { await db.close(); }
});
