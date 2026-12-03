begin;

alter table public.cq_tags
 add column ble_id text unique,
 add column tx_power integer not null default 1 check(tx_power between 0 and 2),
 add constraint cq4_tag_identity check(ble_id is null or (
  claim_protocol is not distinct from 3 and ble_id ~ '^CQ-[0-9A-F]{16}$' and desired_version <= 4294967295
 ));

create schema cq4_private;
revoke all on schema cq4_private from public,anon,authenticated,service_role;
create table cq4_private.capabilities (
 device_id bytea not null references public.cq_devices(device_id),
 -- Retain the device's reuse fence even after account deletion.
 tag_id uuid unique references public.cq_tags(id) on delete set null,
 cap bytea not null check(octet_length(cap)=16 and cap<>decode(repeat('00',16),'hex')),
 primary key(device_id,cap)
);
create table cq4_private.group_keys (
 group_id uuid primary key references public.cq_groups(id) on delete cascade,
 -- Two independent random UUIDs give sufficient entropy without a new extension.
 group_key bytea not null default substring(sha256(uuid_send(gen_random_uuid())||uuid_send(gen_random_uuid())) for 16)
  check(octet_length(group_key)=16 and group_key<>decode(repeat('00',16),'hex'))
);
alter table cq4_private.capabilities enable row level security;
alter table cq4_private.group_keys enable row level security;
revoke all on cq4_private.capabilities,cq4_private.group_keys from public,anon,authenticated,service_role;

-- One claim transaction for both proof formats, under the existing per-device lock.
create function cq4_private.claim(p_op text,p_owner uuid,p_public_key text,p_generation integer,
 p_body text,p_tag_id uuid,p_cap text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
 raw_key bytea; did bytea; prefix bytea; body_bytes bytea; cap_bytes bytea; previous_cap bytea;
 registered public.cq_devices%rowtype; link public.cq3_links%rowtype; nonce public.cq3_challenges%rowtype;
 tag uuid; label text; ts timestamptz;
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
 if p_cap is not null then
  if p_cap !~ '^[0-9a-f]{32}$' or p_cap=repeat('0',32) or p_op<>'finish' then
   return jsonb_build_object('error','invalid_proof');
  end if;
  cap_bytes:=decode(p_cap,'hex');
 end if;
 raw_key:=decode(p_public_key,'hex');
 did:=sha256(raw_key);
 prefix:=decode('43513301','hex')||did||int4send(p_generation)||uuid_send(p_owner);
 body_bytes:=decode(p_body,'hex');
 if substring(body_bytes from 1 for 56)<>prefix then return jsonb_build_object('error','invalid_proof'); end if;
 -- Serialize even before enrollment. The registry row serializes with CQ2/USB and removal.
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
  -- Match CQ3's single outstanding short-lived challenge per account.
  insert into public.cq3_challenges(owner_id,body,expires_at) values(p_owner,body_bytes,ts+interval '60 seconds')
   on conflict(owner_id) do update set body=excluded.body,expires_at=excluded.expires_at
   where public.cq3_challenges.expires_at<=ts+interval '59 seconds';
  if not found then return jsonb_build_object('error','rate_limited'); end if;
  return jsonb_build_object('step','challenge');
 end if;
 if p_generation=link.generation then
  select c.cap into previous_cap from cq4_private.capabilities c where c.tag_id=link.tag_id;
  if previous_cap is distinct from cap_bytes then return jsonb_build_object('error','claim_conflict'); end if;
  if link.claim_body=body_bytes then return jsonb_build_object('step','linked','tag_id',link.tag_id); end if;
 elsif exists(select from cq4_private.capabilities c where c.device_id=did and (cap_bytes is null or c.cap=cap_bytes)) then
  -- No downgrade after CQ4 and no capability reuse across generations: the same P-256 key signs ACKs.
  return jsonb_build_object('error','claim_conflict');
 end if;
 select * into nonce from public.cq3_challenges where owner_id=p_owner for update;
 if nonce.body is distinct from body_bytes then return jsonb_build_object('error','invalid_proof'); end if;
 if nonce.expires_at<=ts then return jsonb_build_object('error','challenge_expired'); end if;
 if registered.device_id is null then
  insert into public.cq_devices(device_id,public_key) values(did,raw_key) on conflict do nothing;
  if not found then return jsonb_build_object('error','forbidden'); end if;
 end if;
 if link.owner_id=p_owner and not link.revoked and link.tag_id is not null
   and (p_generation=link.generation or cap_bytes is null) then
  tag:=link.tag_id;
  if p_generation>link.generation then
   update public.cq_tags set desired_version=desired_version+1,applied_version=null where id=tag;
  end if;
 else
  update public.cq_tags set revoked_at=ts where id=link.tag_id and owner_id=link.owner_id and revoked_at is null;
  if cap_bytes is not null then
   label:='CQ-'||upper(encode(substring(sha256(did||int4send(p_generation)) for 8),'hex'));
  end if;
  insert into public.cq_tags(owner_id,group_id,name,claim_protocol,ble_id) values
   (p_owner,(select id from public.cq_groups where owner_id=p_owner and is_default),'Thẻ mới',3,label) returning id into tag;
  if cap_bytes is not null then
   insert into cq4_private.capabilities(device_id,tag_id,cap) values(did,tag,cap_bytes);
  end if;
 end if;
 insert into public.cq3_links(device_id,owner_id,generation,tag_id,claim_body)
  values(did,p_owner,p_generation,tag,body_bytes)
  on conflict(device_id) do update set owner_id=excluded.owner_id,generation=excluded.generation,
   tag_id=excluded.tag_id,claim_body=excluded.claim_body,revoked=false;
 delete from public.cq3_challenges where owner_id=p_owner;
 return jsonb_build_object('step','linked','tag_id',tag);
end $$;

create or replace function public.cq3_claim(p_op text,p_owner uuid,p_public_key text default null,
 p_generation integer default null,p_body text default null,p_tag_id uuid default null)
returns jsonb language sql security definer set search_path='' as $$
 select cq4_private.claim(p_op,p_owner,p_public_key,p_generation,p_body,p_tag_id,null)
$$;
create function public.cq4_claim(p_op text,p_owner uuid,p_public_key text,p_generation integer,p_body text,p_cap text)
returns jsonb language sql security definer set search_path='' as $$
 select case when p_op='finish' and p_cap is not null
  then cq4_private.claim(p_op,p_owner,p_public_key,p_generation,p_body,null,p_cap)
  else jsonb_build_object('error','invalid_request') end
$$;

create function cq4_private.rotate_keys(p_groups uuid[]) returns void
language sql set search_path='' as $$
 insert into cq4_private.group_keys(group_id) select id from unnest(p_groups) as g(id) order by id
 on conflict(group_id) do update set group_key=excluded.group_key
$$;

create or replace function public.cq_queue_group_policy() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 update public.cq_tags set desired_version=desired_version+1
  where owner_id=new.owner_id and group_id=new.id and revoked_at is null;
 perform cq4_private.rotate_keys(array[new.id]);
 return new;
end $$;

-- Both group moves and revocations go through 005's existing statement trigger.
-- The row move trigger has already queued moved rows. Queue the remaining peers once.
-- ponytail: CQ4 only enrolls into default and retires via revoked_at; queue direct live-group inserts/deletes here if introduced.
create or replace function public.cq_queue_after_revoke() returns trigger
language plpgsql security definer set search_path='' as $$
declare affected uuid[];
begin
 select array_agg(distinct g.id) into affected from old_tags o join new_tags n using(id)
 cross join lateral (values(o.group_id,o.revoked_at is null),(n.group_id,n.revoked_at is null)) m(id,active)
 join public.cq_groups g on g.id=m.id and g.owner_id=o.owner_id
 where (o.group_id,o.revoked_at is null) is distinct from (n.group_id,n.revoked_at is null)
  and m.active and not g.is_default;
 if affected is null then return null; end if;
 update public.cq_tags t set desired_version=t.desired_version+1
 where t.group_id=any(affected) and t.revoked_at is null and not exists(
  select from old_tags o join new_tags n using(id) where o.id=t.id and o.group_id<>n.group_id
 );
 perform cq4_private.rotate_keys(affected);
 return null;
end $$;

-- The new function exits on version-only writes. Do not filter by trigger depth:
-- device disable may legitimately archive a tag from another trigger.
drop trigger cq_revoke_membership on public.cq_tags;
create trigger cq_revoke_membership after update on public.cq_tags
referencing old table as old_tags new table as new_tags for each statement
execute function public.cq_queue_after_revoke();

create function cq4_private.retire_disabled_device() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 update public.cq_tags t set revoked_at=new.disabled_at from public.cq3_links l
 where l.device_id=new.device_id and l.tag_id=t.id and l.owner_id=t.owner_id
  and t.ble_id is not null and t.revoked_at is null;
 if found then update public.cq3_links set revoked=true where device_id=new.device_id; end if;
 return new;
end $$;
create trigger cq4_disable_device after update of disabled_at on public.cq_devices
for each row when (old.disabled_at is null and new.disabled_at is not null)
execute function cq4_private.retire_disabled_device();

create or replace function public.cq_edit_tag(p_tag_id uuid,p_name text,p_group_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); previous uuid; current_group uuid; destination_default boolean;
 new_name text:=btrim(p_name);
begin
 if new_name is null or length(new_name) not between 1 and 64 or p_group_id is null then
  raise exception using errcode='22023',message='Tên hoặc nhóm không hợp lệ';
 end if;
 select t.group_id into previous from public.cq_tags t
  where t.id=p_tag_id and t.owner_id=uid and t.revoked_at is null;
 if not found then raise exception using errcode='42501',message='Không được sửa thẻ'; end if;
 perform g.id from public.cq_groups g where g.owner_id=uid and g.id in (previous,p_group_id)
  order by g.id for no key update;
 select g.is_default into destination_default from public.cq_groups g where g.owner_id=uid and g.id=p_group_id;
 if not found then raise exception using errcode='42501',message='Không được chuyển vào nhóm này'; end if;
 select t.group_id into current_group from public.cq_tags t
  where t.id=p_tag_id and t.owner_id=uid and t.revoked_at is null for update;
 if not found then raise exception using errcode='42501',message='Không được sửa thẻ'; end if;
 if current_group<>previous then raise exception using errcode='40001',message='Nhóm của thẻ vừa thay đổi'; end if;
 if previous<>p_group_id and not destination_default and 16<=
  (select count(*) from public.cq_tags t where t.owner_id=uid and t.group_id=p_group_id and t.revoked_at is null) then
  raise exception using errcode='23514',message='Nhóm thường chỉ chứa tối đa 16 thẻ';
 end if;
 update public.cq_tags t set name=new_name,group_id=p_group_id
  where t.id=p_tag_id and (t.name is distinct from new_name or t.group_id<>p_group_id);
end $$;

create function cq4_private.le_hex(p_value bigint,p_size integer) returns text
language sql immutable set search_path='' as $$
 select string_agg(lpad(to_hex((p_value >> (8*n)) & 255),2,'0'),'' order by n)
 from generate_series(0,p_size-1) as b(n)
$$;

-- One MVCC snapshot for identity, roster, shared key and desired version.
create function cq4_private.snapshot(p_owner uuid,p_tag_id uuid) returns jsonb
language sql stable set search_path='' as $$
 with ready as not materialized (
  select t.id,t.owner_id,t.group_id,t.ble_id,t.tx_power,t.desired_version,c.cap,d.public_key
  from public.cq_tags t join cq4_private.capabilities c on c.tag_id=t.id
  join public.cq3_links l on l.device_id=c.device_id and l.tag_id=t.id and l.owner_id=t.owner_id and not l.revoked
  join public.cq_devices d on d.device_id=l.device_id and d.disabled_at is null
  where t.revoked_at is null and t.ble_id is not null
 ), target as (
  select r.*,g.enabled and not g.is_default as enabled
  from ready r join public.cq_groups g on (g.owner_id,g.id)=(r.owner_id,r.group_id)
  where r.id=p_tag_id and r.owner_id=p_owner
 )
 select jsonb_build_object('ble_id',t.ble_id,'token',encode(t.cap,'hex'),'public_key',encode(t.public_key,'hex'),
  'desired_version',t.desired_version,'members',coalesce(m.members,'[]'::jsonb),
  'config',cq4_private.le_hex(t.desired_version,4)
    || case when m.total>=2 then encode(k.group_key,'hex') else repeat('00',16) end
    || cq4_private.le_hex(case when m.total>=2 then (1 << m.total::integer)-1 else 0 end,2)
    || cq4_private.le_hex(coalesce(m.self_slot,0),1)||cq4_private.le_hex(t.tx_power,1))
 from target t
 cross join lateral (
  select count(*) as total,max(slot) filter(where id=t.id) as self_slot,
   jsonb_agg(jsonb_build_object('id',id,'slot',slot) order by slot) as members
  from (
   select id,row_number() over(order by id)-1 as slot
   from ready where t.enabled and (owner_id,group_id)=(t.owner_id,t.group_id)
  ) roster
 ) m
 left join cq4_private.group_keys k on k.group_id=t.group_id
 where m.total<=16 and (m.total<2 or k.group_key is not null)
$$;

create function public.cq4_context(p_tag_id uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare data jsonb:=cq4_private.snapshot(auth.uid(),p_tag_id);
begin
 if data is null then raise exception using errcode='42501',message='Không được đọc cấu hình thẻ'; end if;
 return data-'public_key';
end $$;

create function public.cq4_set_power(p_tag_id uuid,p_level integer) returns void
language plpgsql security definer set search_path='' as $$
declare current_level integer;
begin
 if p_level is null or p_level not between 0 and 2 then
  raise exception using errcode='22023',message='Công suất không hợp lệ';
 end if;
 select tx_power into current_level from public.cq_tags
 where id=p_tag_id and owner_id=auth.uid() and revoked_at is null and ble_id is not null for update;
 if not found then raise exception using errcode='42501',message='Không được đổi công suất thẻ'; end if;
 if current_level<>p_level then
  update public.cq_tags set tx_power=p_level,desired_version=desired_version+1 where id=p_tag_id;
 end if;
end $$;

create function public.cq4_ack_snapshot(p_owner uuid,p_tag_id uuid) returns jsonb
language sql stable security definer set search_path='' as $$
 select coalesce(cq4_private.snapshot(p_owner,p_tag_id)-'members'-'ble_id',jsonb_build_object('error','not_found'))
$$;

-- Only after Edge verifies the P-256 signature. Re-read the recipe under the tag lock.
create function public.cq4_ack_commit(p_owner uuid,p_tag_id uuid,p_version bigint,p_config text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare data jsonb;
begin
 perform 1 from public.cq_tags where id=p_tag_id and owner_id=p_owner and revoked_at is null
  and ble_id is not null for update;
 if not found then return jsonb_build_object('error','not_found'); end if;
 data:=cq4_private.snapshot(p_owner,p_tag_id);
 if data is null then return jsonb_build_object('error','not_found'); end if;
 if (data->>'desired_version')::bigint is distinct from p_version or data->>'config' is distinct from p_config then
  return jsonb_build_object('error','stale_config');
 end if;
 update public.cq_tags set applied_version=p_version where id=p_tag_id and applied_version is distinct from p_version;
 return jsonb_build_object('step','applied','version',p_version);
end $$;

revoke all on all functions in schema cq4_private from public,anon,authenticated,service_role;
revoke all on function public.cq4_claim(text,uuid,text,integer,text,text),public.cq4_ack_snapshot(uuid,uuid),
 public.cq4_ack_commit(uuid,uuid,bigint,text),public.cq4_context(uuid),public.cq4_set_power(uuid,integer)
 from public,anon,authenticated,service_role;
grant execute on function public.cq4_claim(text,uuid,text,integer,text,text),public.cq4_ack_snapshot(uuid,uuid),
 public.cq4_ack_commit(uuid,uuid,bigint,text) to service_role;
grant execute on function public.cq4_context(uuid),public.cq4_set_power(uuid,integer) to authenticated;

commit;
