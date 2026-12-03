import assert from 'node:assert/strict';
import { readFile, readdir } from 'node:fs/promises';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { test } from 'node:test';

const pglite = process.env.CQ_PGLITE_DIR;
const { PGlite } = await import(pglite ? pathToFileURL(join(pglite, 'dist', 'index.js')) : '@electric-sql/pglite');
const a = 'c4000000-0000-4000-8000-000000000001';
const b = 'c4000000-0000-4000-8000-000000000002';
const board = async () => {
  const k = await crypto.subtle.generateKey({ name:'ECDSA', namedCurve:'P-256' }, true, ['sign','verify']);
  const point = Buffer.from(await crypto.subtle.exportKey('raw', k.publicKey));
  const did = Buffer.from(await crypto.subtle.digest('SHA-256', point)).toString('hex');
  return { point: point.toString('hex'), did, key:k.privateKey };
};

async function dbFixture(run) {
  const db = new PGlite();
  try {
    await db.exec(`create role anon; create role authenticated; create role service_role;
      create schema auth; create table auth.users(id uuid primary key);
      create function auth.uid() returns uuid language sql stable as
      $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
      grant usage on schema auth to anon,authenticated,service_role;`);
    const dir = new URL('../migrations/', import.meta.url);
    for (const name of (await readdir(dir)).filter(x=>x.endsWith('.sql')).sort()) {
      await db.exec(await readFile(new URL(name,dir),'utf8'));
    }
    const sql = (q, ...args) => db.query(q,args);
    const one = async (q,...args) => (await sql(q,...args)).rows[0]?.value;
    const as = async (role, owner, q, ...args) => {
      await db.exec(`set role ${role}`);
      try {
        await sql(`select set_config('request.jwt.claim.sub',$1,false)`,owner??'');
        return await one(q,...args);
      } finally { await db.exec('reset role'); }
    };
    await sql('insert into auth.users values ($1),($2)',a,b);
    const enroll = async (d,vehicle,owner=a,gen=1) => {
      const g=Buffer.alloc(4); g.writeUInt32BE(gen);
      const prefix='43513301'+d.did+g.toString('hex')+owner.replaceAll('-','');
      const body=prefix+Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('hex');
      await sql('delete from public.cq3_challenges where owner_id=$1',owner);
      const start=vehicle?`public.cqv_claim('begin',$1,$2,$3,$4,null)`:`public.cq3_claim('begin',$1,$2,$3,$4)`;
      assert.deepEqual(await as('service_role',null,`select ${start} as value`,owner,d.point,gen,body),{step:'challenge'});
      const fn=vehicle?'cqv_claim':'cq4_claim';
      const linked=await as('service_role',null,`select public.${fn}('finish',$1,$2,$3,$4,$5) as value`,owner,d.point,gen,body,Buffer.from(crypto.getRandomValues(new Uint8Array(16))).toString('hex'));
      assert.equal(linked.step,'linked');
      return linked.tag_id;
    };
    await run({sql,one,as,enroll});
  } finally { await db.close(); }
}

test('vehicle monitor and ingest: readiness ACK, durable dedup, command expiry and owner isolation', () => dbFixture(async f => {
  const installed = await f.one(`select to_regprocedure('public.cqv_ingest(text,text,text)') is not null as value`);
  assert.equal(installed,true,'vehicle ingest migration is not installed');
  const car=await board(), tag=await board();
  const carId=await f.enroll(car,true), monitorId=await f.enroll(tag,false);
  const group=await f.one(`insert into public.cq_groups(owner_id,name,enabled) values($1,'Nhóm xe',true) returning id as value`,a);
  await f.as('authenticated',a,`select public.cq_edit_tag($1,'Chìa khóa',$2)`,monitorId,group);
  await assert.rejects(f.as('authenticated',a,`select public.cq_edit_tag($1,'Xe',$2)`,carId,group),{code:'23514'});
  await assert.rejects(f.as('authenticated',b,`select public.cqv_set_monitor($1,$2)`,carId,monitorId),{code:'42501'});
  assert.equal(await f.as('authenticated',a,`select public.cqv_set_monitor($1,$2) as value`,carId,monitorId),true);
  assert.equal(await f.as('authenticated',a,`select monitor_ready as value from public.cq_vehicles where tag_id=$1`,carId),false);
  const ctx=await f.as('authenticated',a,`select public.cqv_monitor_context($1) as value`,monitorId);
  assert.match(ctx.config,/^[0-9a-f]{40}$/);
  assert.equal(await f.as('authenticated',b,`select count(*)::int as value from public.cq_vehicles`),0);
  await assert.rejects(f.as('authenticated',b,`select public.cqv_monitor_context($1)`,monitorId),{code:'42501'});
  await assert.rejects(f.as('authenticated',a,`select public.cqv_monitor_commit($1,$2,$3)`,a,monitorId,ctx.config),{code:'42501'});
  assert.equal((await f.as('service_role',null,`select public.cqv_monitor_commit($1,$2,$3) as value`,a,monitorId,ctx.config)).step,'applied');
  assert.equal(await f.as('authenticated',a,`select monitor_ready as value from public.cq_vehicles where tag_id=$1`,carId),true);
  assert.equal(await f.as('authenticated',a,`select public.cqv_settings($1,7,'[{"days_mask":31,"minute":480}]') as value`,carId),true);
  const req=await f.as('authenticated',a,`select public.cqv_request($1,'start') as value`,carId);
  assert.equal(req,1);
  const packet=Buffer.alloc(40);
  packet.write('CQT1'); packet.writeUInt32BE(1,4); packet.writeUInt32LE(1,8); packet.writeUInt32LE(1,12);
  const ingest=(p=packet)=>f.as('service_role',null,`select public.cqv_ingest($1,$2,$3) as value`,car.did,car.point,p.toString('hex'));
  const result=await ingest();
  assert.match(result.reply,/^CQV1\|\d+\|\d+\|2\|[0-9a-f]{32}\|7\|31:480\|S\|1\|\d+$/);
  assert.deepEqual(await ingest(),{duplicate:true});
  packet.writeUInt16LE(3749,22);
  assert.deepEqual(await ingest(),{error:'report_conflict'});
  packet.writeUInt32LE(2,12); packet[20]=4; packet[21]=64; packet.writeUInt32LE(1,36);
  assert.match((await ingest()).reply,/\|N\|0\|0$/);
  assert.ok(await f.as('authenticated',a,`select request_ack_at as value from public.cq_vehicles where tag_id=$1`,carId));
  assert.equal(await f.as('authenticated',b,'select count(*)::int as value from public.cq_vehicle_events'),0);
  assert.equal(await f.as('authenticated',a,'select count(*)::int as value from public.cq_vehicle_events'),2);
  const defaultGroup=await f.one('select id as value from public.cq_groups where owner_id=$1 and is_default',a);
  await f.as('authenticated',a,`select public.cq_edit_tag($1,'Chìa khóa',$2)`,monitorId,defaultGroup);
  assert.equal(await f.as('authenticated',a,`select monitor_id as value from public.cq_vehicles where tag_id=$1`,carId),null);
  assert.match((await f.as('authenticated',a,`select public.cqv_monitor_context($1) as value`,monitorId)).config,/^[0-9a-f]{8}0{32}$/);
  assert.deepEqual(await f.as('service_role',null,`select public.cqv_monitor_commit($1,$2,$3) as value`,a,monitorId,ctx.config),{error:'stale_config'});
  await f.as('service_role',null,`select public.cq3_claim('remove',$1,null,null,null,$2)`,a,carId);
  packet.writeUInt32LE(3,12);
  assert.deepEqual(await ingest(),{error:'not_found'});
}));
