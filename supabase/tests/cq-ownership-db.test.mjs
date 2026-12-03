import assert from 'node:assert/strict';
import { readFile, readdir } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import { join } from 'node:path';
import { test } from 'node:test';

const dir = process.env.CQ_PGLITE_DIR;
const { PGlite } = dir ? await import(pathToFileURL(join(dir, 'dist', 'index.js'))) : await import('@electric-sql/pglite');
const sql = path => readFile(new URL(path, import.meta.url), 'utf8');

test('migration chain and isolated SQL checks', async () => {
  const db = new PGlite();
  try {
    await db.exec(`create role anon; create role authenticated; create role service_role;
      create schema auth; create table auth.users (id uuid primary key);
      create function auth.uid() returns uuid language sql stable as
      $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
      grant usage on schema auth to anon, authenticated, service_role;`);
    const migrations = (await readdir(new URL('../migrations/', import.meta.url))).filter(n => n.endsWith('.sql')).sort();
    assert.ok(migrations.includes('202611290003_ownership.sql'), 'ownership migration must exist');
    for (const name of migrations) await db.exec(await sql(`../migrations/${name}`));
    for (const file of ['ownership.sql', 'group_config.sql', 'cq-ownership.sql', 'tag_settings.sql', 'revoked_group_config.sql']) await db.exec(await sql(file));
  } finally {
    await db.close();
  }
});
