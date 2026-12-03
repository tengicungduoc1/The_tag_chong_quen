-- CQ3 update for the Chống Quên schema already at migration 004 or later.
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
 -- 202611300005_revoked_group_config.sql
 if not (to_regprocedure('public.cq_queue_after_revoke()') is not null or exists (select from pg_trigger where tgrelid='public.cq_tags'::regclass and tgname='cq_revoke_membership' and not tgisinternal)) then
create function public.cq_queue_after_revoke() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 with affected as (
  select distinct o.owner_id, o.group_id
  from old_tags o join new_tags n using(id)
  where o.revoked_at is null and n.revoked_at is not null
 )
 update public.cq_tags t
 set desired_version=t.desired_version+1
 from affected a join public.cq_groups g on (g.owner_id,g.id)=(a.owner_id,a.group_id)
 where (t.owner_id,t.group_id)=(a.owner_id,a.group_id)
  and not g.is_default and t.revoked_at is null;
 return null;
end $$;
revoke all on function public.cq_queue_after_revoke() from public,anon,authenticated,service_role;
-- Transition rows coalesce multiple revocations. The version update also fires this
-- statement trigger; skip the nested invocation before issuing another update.
create trigger cq_revoke_membership after update on public.cq_tags
referencing old table as old_tags new table as new_tags for each statement
when (pg_trigger_depth()=0) execute function public.cq_queue_after_revoke();
 elsif not (to_regprocedure('public.cq_queue_after_revoke()') is not null and exists (select from pg_trigger where tgrelid='public.cq_tags'::regclass and tgname='cq_revoke_membership' and not tgisinternal)) then
  raise exception 'Migration áp dở: 202611300005_revoked_group_config.sql';
 end if;
 -- 202611300006_tag_appearance.sql
 if not (exists (select from pg_attribute where attrelid='public.cq_tags'::regclass and attname='icon' and not attisdropped) or exists (select from pg_attribute where attrelid='public.cq_tags'::regclass and attname='color' and not attisdropped) or to_regprocedure('public.cq_edit_tag_appearance(uuid,text,uuid,text,text)') is not null) then
alter table public.cq_tags
 add column icon text check (icon in ('tag','wallet','key','bag')),
 add column color text check (color in ('blue','green','purple','orange'));

-- Reuse ownership checks, group locking and versioning. Both writes roll back together.
create function public.cq_edit_tag_appearance(p_tag_id uuid,p_name text,p_group_id uuid,p_icon text,p_color text)
returns void language plpgsql security definer set search_path='' as $$
begin
 perform public.cq_edit_tag(p_tag_id,p_name,p_group_id);
 update public.cq_tags set icon=p_icon,color=p_color
 where id=p_tag_id and owner_id=auth.uid() and revoked_at is null
 and (icon,color) is distinct from (p_icon,p_color);
end $$;
revoke all on function public.cq_edit_tag_appearance(uuid,text,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.cq_edit_tag_appearance(uuid,text,uuid,text,text) to authenticated;
 elsif not (exists (select from pg_attribute where attrelid='public.cq_tags'::regclass and attname='icon' and not attisdropped) and exists (select from pg_attribute where attrelid='public.cq_tags'::regclass and attname='color' and not attisdropped) and to_regprocedure('public.cq_edit_tag_appearance(uuid,text,uuid,text,text)') is not null) then
  raise exception 'Migration áp dở: 202611300006_tag_appearance.sql';
 end if;
 -- 202611300007_cq3_claim.sql
 if not (exists (select from pg_attribute where attrelid='public.cq_tags'::regclass and attname='claim_protocol' and not attisdropped) or to_regclass('public.cq3_links') is not null or to_regclass('public.cq3_challenges') is not null or to_regprocedure('public.cq3_claim(text,uuid,text,integer,text,uuid)') is not null) then
create table public.cq3_links (
 device_id bytea primary key references public.cq_devices(device_id),
 owner_id uuid not null,
 generation integer not null check(generation>0),
 tag_id uuid unique references public.cq_tags(id) on delete set null,
 claim_body bytea not null check(octet_length(claim_body)=88),
 revoked boolean not null default false
);
create table public.cq3_challenges (
 owner_id uuid primary key references auth.users(id) on delete cascade,
 body bytea not null check(octet_length(body)=88),
 expires_at timestamptz not null
);
alter table public.cq_tags add column claim_protocol smallint not null default 2 check(claim_protocol in (2,3));

alter table public.cq3_links enable row level security;
alter table public.cq3_challenges enable row level security;
revoke all on public.cq3_links,public.cq3_challenges from public,anon,authenticated,service_role;

-- CQ2 only trusts station-provisioned identities, never identities first registered by CQ3.
create or replace function public.cq_claim_key(p_device text) returns text
language sql stable security definer set search_path='' as $$
 select encode(d.public_key,'hex') from public.cq_devices d
 where d.device_id=decode(p_device,'hex') and d.disabled_at is null
 and not exists (select from public.cq3_links l where l.device_id=d.device_id)
$$;

-- Edge checks Google Auth and the signature before calling finish. The server
-- challenge is never a credential on its own. All mutations here are atomic.
create function public.cq3_claim(p_op text,p_owner uuid,p_public_key text default null,
 p_generation integer default null,p_body text default null,p_tag_id uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 raw_key bytea; did bytea; prefix bytea; body_bytes bytea; registered public.cq_devices%rowtype;
 link public.cq3_links%rowtype; nonce public.cq3_challenges%rowtype; tag uuid; ts timestamptz;
begin
 if p_owner is null or p_op is null or p_op not in ('begin','finish','remove') then
  return jsonb_build_object('error','invalid_request');
 end if;
 if p_op='remove' then
  select device_id into did from public.cq3_links where tag_id=p_tag_id and owner_id=p_owner;
  if not found then return jsonb_build_object('error','not_found'); end if;
  perform 1 from public.cq_devices where device_id=did for update;
  update public.cq3_links set revoked=true where device_id=did and tag_id=p_tag_id and owner_id=p_owner;
  if not found then return jsonb_build_object('error','not_found'); end if;
  update public.cq_tags set revoked_at=clock_timestamp() where id=p_tag_id and owner_id=p_owner and revoked_at is null;
  return jsonb_build_object('step','removed');
 end if;
 if p_public_key is null or p_public_key !~ '^04[0-9a-f]{128}$'
  or p_generation is null or p_generation<1 or p_body is null or p_body !~ '^[0-9a-f]{176}$' then
  return jsonb_build_object('error','invalid_request');
 end if;
 raw_key:=decode(p_public_key,'hex');
 did:=sha256(raw_key);
 prefix:=decode('43513301','hex')||did||int4send(p_generation)||uuid_send(p_owner);
 body_bytes:=decode(p_body,'hex');
 if substring(body_bytes from 1 for 56)<>prefix then return jsonb_build_object('error','invalid_proof'); end if;
 -- Serialize requests by device even before enrollment; the registry row also
 -- serializes against CQ2/USB for already registered devices.
 perform pg_advisory_xact_lock(hashtextextended(encode(did,'hex'),3));
 select * into registered from public.cq_devices where device_id=did for update;
 select * into link from public.cq3_links where device_id=did;
 if registered.device_id is not null and (registered.disabled_at is not null or link.device_id is null
   or registered.public_key<>raw_key) then return jsonb_build_object('error','forbidden'); end if;
 if p_generation<link.generation then return jsonb_build_object('error','stale_generation'); end if;
 if p_generation=link.generation and (link.owner_id<>p_owner or link.revoked or link.tag_id is null) then
  return jsonb_build_object('error','claim_conflict');
 end if;
 ts:=clock_timestamp();
 if p_op='begin' then
  -- ponytail: one outstanding challenge per account; no stale rows accumulate per device.
  insert into public.cq3_challenges(owner_id,body,expires_at) values(p_owner,body_bytes,ts+interval '60 seconds')
   on conflict(owner_id) do update set body=excluded.body,expires_at=excluded.expires_at
   where public.cq3_challenges.expires_at<=ts+interval '59 seconds';
  if not found then return jsonb_build_object('error','rate_limited'); end if;
  return jsonb_build_object('step','challenge');
 end if;
 if p_generation=link.generation and link.claim_body=body_bytes then
  return jsonb_build_object('step','linked','tag_id',link.tag_id);
 end if;
 select * into nonce from public.cq3_challenges where owner_id=p_owner for update;
 if nonce.body is distinct from body_bytes then return jsonb_build_object('error','invalid_proof'); end if;
 if nonce.expires_at<=ts then return jsonb_build_object('error','challenge_expired'); end if;
 if registered.device_id is null then
  insert into public.cq_devices(device_id,public_key) values(did,raw_key) on conflict do nothing;
  if not found then return jsonb_build_object('error','forbidden'); end if;
 end if;
 if link.owner_id=p_owner and not link.revoked and link.tag_id is not null then
  tag:=link.tag_id;
  if p_generation>link.generation then
   update public.cq_tags set desired_version=desired_version+1,applied_version=null where id=tag;
  end if;
 else
  update public.cq_tags set revoked_at=ts where id=link.tag_id and owner_id=link.owner_id and revoked_at is null;
  insert into public.cq_tags(owner_id,group_id,name,claim_protocol) values
   (p_owner,(select id from public.cq_groups where owner_id=p_owner and is_default),'Thẻ mới',3) returning id into tag;
 end if;
 insert into public.cq3_links(device_id,owner_id,generation,tag_id,claim_body)
  values(did,p_owner,p_generation,tag,body_bytes)
  on conflict(device_id) do update set owner_id=excluded.owner_id,generation=excluded.generation,
   tag_id=excluded.tag_id,claim_body=excluded.claim_body,revoked=false;
 delete from public.cq3_challenges where owner_id=p_owner;
 return jsonb_build_object('step','linked','tag_id',tag);
end $$;
revoke all on function public.cq3_claim(text,uuid,text,integer,text,uuid) from public,anon,authenticated,service_role;
grant execute on function public.cq3_claim(text,uuid,text,integer,text,uuid) to service_role;
 elsif not (exists (select from pg_attribute where attrelid='public.cq_tags'::regclass and attname='claim_protocol' and not attisdropped) and to_regclass('public.cq3_links') is not null and to_regclass('public.cq3_challenges') is not null and to_regprocedure('public.cq3_claim(text,uuid,text,integer,text,uuid)') is not null) then
  raise exception 'Migration áp dở: 202611300007_cq3_claim.sql';
 end if;
end;
$cq_update$;
commit;
