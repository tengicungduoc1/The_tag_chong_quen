import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';

const read = path => readFile(new URL(path, import.meta.url), 'utf8');
const column = name => `exists (select from pg_attribute where attrelid='public.cq_tags'::regclass and attname='${name}' and not attisdropped)`;
const migrations = [
  ['202611300005_revoked_group_config.sql', [
    "to_regprocedure('public.cq_queue_after_revoke()') is not null",
    "exists (select from pg_trigger where tgrelid='public.cq_tags'::regclass and tgname='cq_revoke_membership' and not tgisinternal)",
  ]],
  ['202611300006_tag_appearance.sql', [
    column('icon'), column('color'),
    "to_regprocedure('public.cq_edit_tag_appearance(uuid,text,uuid,text,text)') is not null",
  ]],
  ['202611300007_cq3_claim.sql', [
    column('claim_protocol'), "to_regclass('public.cq3_links') is not null",
    "to_regclass('public.cq3_challenges') is not null",
    "to_regprocedure('public.cq3_claim(text,uuid,text,integer,text,uuid)') is not null",
  ]],
];

export async function updateSql() {
  const sections = await Promise.all(migrations.map(async ([file, checks]) => {
    const source = await read(`migrations/${file}`);
    if (!/^begin;\s/i.test(source) || !/commit;\s*$/i.test(source) || source.includes('$cq_update$')) throw new Error(`Unexpected transaction: ${file}`);
    const body = source.replace(/^begin;\s*/i, '').replace(/commit;\s*$/i, '').trimEnd();
    return ` -- ${file}\n if not (${checks.join(' or ')}) then\n${body}\n elsif not (${checks.join(' and ')}) then\n  raise exception 'Migration áp dở: ${file}';\n end if;`;
  }));
  return `-- CQ3 update for the Chống Quên schema already at migration 004 or later.
-- Generated from repository migrations; do not mix with CLI history without reconciliation.
begin;
do $cq_update$
begin
 perform pg_advisory_xact_lock(13835077);
 if to_regprocedure('public.cq_edit_tag(uuid,text,uuid)') is null
    or to_regclass('public.cq_devices') is null
    or to_regclass('public.cq_claim_links') is null
    or to_regclass('public.cq_tags') is null then
  raise exception 'Cần có migration 004 và các migration trước đó';
 end if;
${sections.join('\n')}
end;
$cq_update$;
commit;
`;
}

export async function edgeSource() {
  const implementation = await read('functions/cq-ownership/ownership.mjs');
  const entry = await read('functions/cq-ownership/index.ts');
  const src = implementation.replace(/^export function createOwnershipHandler/m, 'function createOwnershipHandler') + '\n' +
    entry.replace(/^import \{ createOwnershipHandler \} from '\.\/ownership\.mjs';\r?\n/m, '');
  if (/^\s*(?:import|export)\s/m.test(src)) throw new Error('Edge Function must be self-contained');
  return src;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const dir = new URL('deploy-cq3/', import.meta.url);
  const [sql, edge] = await Promise.all([updateSql(), edgeSource()]);
  await mkdir(dir, { recursive: true });
  await Promise.all([
    writeFile(new URL('cap-nhat.sql', dir), sql, { flag: 'wx' }),
    writeFile(new URL('index.ts', dir), edge, { flag: 'wx' }),
  ]);
  console.log('Tệp cục bộ: supabase/deploy-cq3/cap-nhat.sql và index.ts. Chưa triển khai.');
}
