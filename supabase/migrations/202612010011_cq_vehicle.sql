begin;

alter table public.cq_tags add column kind text not null default 'ordinary' check (kind in ('ordinary','vehicle'));
alter table public.cq3_challenges add column kind text not null default 'ordinary' check (kind in ('ordinary','vehicle'));

create table public.cq_vehicles (
 tag_id uuid primary key references public.cq_tags(id) on delete cascade,
 monitor_id uuid unique references public.cq_tags(id) on delete set null,
 monitor_ready boolean not null default false,
 revision bigint not null default 1 check (revision between 1 and 4294967295),
 applied_revision bigint not null default 0,
 interval_min int not null default 5 check (interval_min between 1 and 59),
 schedules jsonb not null default '[]',
 status jsonb, last_fix jsonb,
 request_id bigint not null default 0,
 request_action text check (request_action in ('start','cancel')),
 request_expires_at timestamptz, request_ack_at timestamptz
);
create table public.cq_vehicle_events (
 tag_id uuid not null references public.cq_vehicles(tag_id) on delete cascade,
 boot bigint not null, seq bigint not null,
 kind int not null, flags int not null, battery_mv int,
 lat numeric, lng numeric, fix_at timestamptz, ref bigint not null,
 received_at timestamptz not null,
 wire_hash bytea not null,
 primary key(tag_id,boot,seq)
);
create index cq_vehicle_events_recent on public.cq_vehicle_events(tag_id, received_at desc,boot desc,seq desc);
create table cq4_private.monitors (
 tag_id uuid primary key references public.cq_tags(id) on delete cascade,
 version bigint not null check(version between 1 and 4294967295),
 monitor_key bytea not null check(octet_length(monitor_key)=16)
);
alter table public.cq_vehicles enable row level security;
alter table public.cq_vehicle_events enable row level security;
alter table cq4_private.monitors enable row level security;
revoke all on public.cq_vehicles, public.cq_vehicle_events, cq4_private.monitors from public,anon,authenticated,service_role;
grant select on public.cq_vehicles to authenticated;
grant select(tag_id,boot,seq,kind,flags,battery_mv,lat,lng,fix_at,ref,received_at) on public.cq_vehicle_events to authenticated;
create policy cq_vehicle_owner on public.cq_vehicles for select to authenticated
 using (exists (select 1 from public.cq_tags t where t.id=tag_id and t.owner_id=auth.uid() and t.revoked_at is null));
create policy cq_vehicle_event_owner on public.cq_vehicle_events for select to authenticated
 using (exists (select 1 from public.cq_tags t where t.id=tag_id and t.owner_id=auth.uid() and t.revoked_at is null));

-- Keep CQ3/CQ4 enrollment, but bind a physical signing identity to one device kind,
-- even after removal, reset or deletion of its previous account.
create table cq4_private.device_kinds (
 device_id bytea primary key references public.cq_devices(device_id),
 kind text not null check(kind in ('ordinary','vehicle'))
);
insert into cq4_private.device_kinds select device_id,'ordinary' from public.cq_devices;
alter table cq4_private.device_kinds enable row level security;
revoke all on cq4_private.device_kinds from public,anon,authenticated,service_role;

alter function cq4_private.claim(text,uuid,text,integer,text,uuid,text) rename to claim_base;
create function cq4_private.claim_kind(p_op text,p_owner uuid,p_public_key text,p_generation int,
 p_body text,p_tag_id uuid,p_cap text,p_kind text) returns jsonb
language plpgsql set search_path='' as $$
declare got jsonb; did bytea; typ text; tag uuid;
begin
 if p_op in ('begin','finish') and p_public_key ~ '^04[0-9a-f]{128}$' then
  did:=sha256(decode(p_public_key,'hex'));
  perform pg_advisory_xact_lock(hashtextextended(encode(did,'hex'),3));
  select kind into typ from cq4_private.device_kinds where device_id=did;
  if typ is not null and typ<>p_kind then return jsonb_build_object('error','forbidden'); end if;
  if p_op='finish' and p_body ~ '^[0-9a-f]{176}$' then
   select kind into typ from public.cq3_challenges
    where owner_id=p_owner and body=decode(p_body,'hex') for update;
   if found and typ<>p_kind then return jsonb_build_object('error','invalid_proof'); end if;
  end if;
 end if;
 got:=cq4_private.claim_base(p_op,p_owner,p_public_key,p_generation,p_body,p_tag_id,p_cap);
 if got->>'step'='challenge' then
  update public.cq3_challenges set kind=p_kind where owner_id=p_owner;
 elsif got->>'step'='linked' and did is not null then
  insert into cq4_private.device_kinds values(did,p_kind) on conflict do nothing;
  if p_kind='vehicle' then
   tag:=(got->>'tag_id')::uuid;
   update public.cq_tags set kind='vehicle',name='Hộp xe' where id=tag and kind='ordinary';
   insert into public.cq_vehicles(tag_id) values(tag) on conflict do nothing;
  end if;
 end if;
 return got;
end $$;
create function cq4_private.claim(p_op text,p_owner uuid,p_public_key text,p_generation int,
 p_body text,p_tag_id uuid,p_cap text) returns jsonb language sql set search_path='' as $$
 select cq4_private.claim_kind(p_op,p_owner,p_public_key,p_generation,p_body,p_tag_id,p_cap,'ordinary')
$$;
create function public.cqv_claim(p_op text,p_owner uuid,p_public_key text,p_generation int,p_body text,p_cap text)
returns jsonb language sql security definer set search_path='' as $$
 select case when (p_op='begin' and p_cap is null) or (p_op='finish' and p_cap is not null) then
  cq4_private.claim_kind(p_op,p_owner,p_public_key,p_generation,p_body,null,p_cap,'vehicle')
  else jsonb_build_object('error','invalid_request') end
$$;

-- No vehicle in an ordinary roster or ordinary GATT config recipe, including the default group.
create or replace function cq4_private.snapshot(p_owner uuid,p_tag_id uuid) returns jsonb
language sql stable set search_path='' as $$
 with ready as not materialized (
  select t.id,t.owner_id,t.group_id,t.ble_id,t.tx_power,t.desired_version,c.cap,d.public_key
  from public.cq_tags t join cq4_private.capabilities c on c.tag_id=t.id
  join public.cq3_links l on l.device_id=c.device_id and l.tag_id=t.id and l.owner_id=t.owner_id and not l.revoked
  join public.cq_devices d on d.device_id=l.device_id and d.disabled_at is null
  where t.revoked_at is null and t.ble_id is not null and t.kind='ordinary'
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
 from target t cross join lateral (
  select count(*) as total,max(slot) filter(where id=t.id) as self_slot,
   jsonb_agg(jsonb_build_object('id',id,'slot',slot) order by slot) as members
  from (select id,row_number() over(order by id)-1 as slot
   from ready where t.enabled and (owner_id,group_id)=(t.owner_id,t.group_id)) roster
 ) m left join cq4_private.group_keys k on k.group_id=t.group_id
 where m.total<=16 and (m.total<2 or k.group_key is not null)
$$;

create or replace function public.cq4_set_power(p_tag_id uuid,p_level integer) returns void
language plpgsql security definer set search_path='' as $$
declare current_level integer;
begin
 if p_level is null or p_level not between 0 and 2 then
  raise exception using errcode='22023',message='Công suất không hợp lệ';
 end if;
 select tx_power into current_level from public.cq_tags where id=p_tag_id and owner_id=auth.uid()
  and revoked_at is null and ble_id is not null and kind='ordinary' for update;
 if not found then raise exception using errcode='42501',message='Không được đổi công suất thẻ'; end if;
 if current_level<>p_level then
  update public.cq_tags set tx_power=p_level,desired_version=desired_version+1 where id=p_tag_id;
 end if;
end $$;

create function cq4_private.vehicle_group() returns trigger language plpgsql set search_path='' as $$
begin
 if old.kind='vehicle' and old.group_id<>new.group_id then
  raise exception using errcode='23514', message='Hộp xe không tham gia nhóm chống quên';
 end if;
 return new;
end $$;
create trigger cq_vehicle_group before update of group_id on public.cq_tags
 for each row execute function cq4_private.vehicle_group();

create function cq4_private.rotate_monitor(p_id uuid,p_new boolean) returns void language sql set search_path='' as $$
 insert into cq4_private.monitors values(p_id,1,
  case when p_new then substring(sha256(uuid_send(gen_random_uuid())||uuid_send(gen_random_uuid())) for 16)
       else decode(repeat('0',32),'hex') end)
 on conflict(tag_id) do update set version=cq4_private.monitors.version+1, monitor_key=excluded.monitor_key
$$;
create function cq4_private.monitor_changed() returns trigger
language plpgsql security definer set search_path='' as $$
declare monitor uuid;
begin
 if (old.group_id,old.revoked_at) is not distinct from (new.group_id,new.revoked_at) then return new; end if;
 if old.kind='vehicle' and new.revoked_at is not null then
  select monitor_id into monitor from public.cq_vehicles where tag_id=old.id for update;
  if monitor is not null then
   update public.cq_vehicles set monitor_id=null,monitor_ready=false,revision=revision+1 where tag_id=old.id;
   perform cq4_private.rotate_monitor(monitor,false);
  end if;
 elsif old.kind='ordinary' then
  update public.cq_vehicles set monitor_id=null,monitor_ready=false,revision=revision+1 where monitor_id=old.id;
  if found then perform cq4_private.rotate_monitor(old.id,false); end if;
 end if;
 return new;
end $$;
create trigger cq_monitor_membership after update of group_id,revoked_at on public.cq_tags
 for each row execute function cq4_private.monitor_changed();

create function cq4_private.lock_vehicle(p_tag uuid,p_owner uuid) returns public.cq_vehicles
language plpgsql set search_path='' as $$
declare v public.cq_vehicles;
begin
 if p_owner is null then raise exception using errcode='42501',message='Không có quyền với hộp xe'; end if;
 perform 1 from public.cq_tags where id=p_tag and owner_id=p_owner and kind='vehicle' and revoked_at is null for update;
 if not found then raise exception using errcode='42501',message='Không có quyền với hộp xe'; end if;
 select * into v from public.cq_vehicles where tag_id=p_tag for update;
 if not found then raise exception using errcode='42501',message='Hộp xe chưa được ghép'; end if;
 return v;
end $$;
create function public.cqv_set_monitor(p_tag_id uuid,p_monitor_id uuid) returns boolean
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); old public.cq_vehicles;
begin
 if p_monitor_id is not null then
  perform 1 from public.cq_tags t join public.cq_groups g on g.id=t.group_id
   where t.id=p_monitor_id and t.owner_id=uid and t.kind='ordinary' and t.ble_id is not null
    and t.revoked_at is null and not g.is_default for update of t;
  if not found then raise exception using errcode='42501',message='Chọn thẻ thường đã ghép và có nhóm'; end if;
 end if;
 old:=cq4_private.lock_vehicle(p_tag_id,uid);
 if old.monitor_id is not distinct from p_monitor_id then return true; end if;
 if p_monitor_id is not null and exists(select from public.cq_vehicles where monitor_id=p_monitor_id) then
  raise exception using errcode='23505',message='Thẻ đang giám sát hộp khác';
 end if;
 if old.monitor_id is not null then perform cq4_private.rotate_monitor(old.monitor_id,false); end if;
 if p_monitor_id is not null then perform cq4_private.rotate_monitor(p_monitor_id,true); end if;
 update public.cq_vehicles set monitor_id=p_monitor_id,monitor_ready=false,revision=revision+1 where tag_id=p_tag_id;
 return true;
end $$;

create function cq4_private.monitor_snapshot(p_owner uuid,p_tag uuid) returns jsonb
language sql stable set search_path='' as $$
 select jsonb_build_object('ble_id',t.ble_id,'public_key',encode(d.public_key,'hex'),'token',encode(c.cap,'hex'),
  'version',m.version,'config',cq4_private.le_hex(m.version,4)||encode(m.monitor_key,'hex'))
 from public.cq_tags t join cq4_private.monitors m on m.tag_id=t.id
 join cq4_private.capabilities c on c.tag_id=t.id
 join public.cq3_links l on l.device_id=c.device_id and l.tag_id=t.id and l.owner_id=t.owner_id and not l.revoked
 join public.cq_devices d on d.device_id=l.device_id and d.disabled_at is null
 where t.id=p_tag and t.owner_id=p_owner and t.kind='ordinary' and t.ble_id is not null and t.revoked_at is null
$$;
create function public.cqv_monitor_context(p_tag_id uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare d jsonb:=cq4_private.monitor_snapshot(auth.uid(),p_tag_id);
begin
 if d is null then raise exception using errcode='42501',message='Không có cấu hình giám sát cho thẻ'; end if;
 return d-'public_key';
end $$;
create function public.cqv_monitor_snapshot(p_owner uuid,p_tag_id uuid) returns jsonb
language sql stable security definer set search_path='' as $$
 select coalesce(cq4_private.monitor_snapshot(p_owner,p_tag_id),jsonb_build_object('error','not_found'))
$$;
create function public.cqv_monitor_commit(p_owner uuid,p_tag_id uuid,p_config text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare d jsonb;
begin
 perform 1 from public.cq_tags where id=p_tag_id and owner_id=p_owner and revoked_at is null for update;
 if not found then return jsonb_build_object('error','not_found'); end if;
 perform 1 from public.cq_vehicles where monitor_id=p_tag_id for update;
 perform 1 from cq4_private.monitors where tag_id=p_tag_id for update;
 d:=cq4_private.monitor_snapshot(p_owner,p_tag_id);
 if d is null then return jsonb_build_object('error','not_found'); end if;
 if d->>'config' is distinct from p_config then return jsonb_build_object('error','stale_config'); end if;
 update public.cq_vehicles set monitor_ready=true,revision=revision+1 where monitor_id=p_tag_id and not monitor_ready;
 return jsonb_build_object('step','applied','version',(d->>'version')::bigint);
end $$;

create function public.cqv_settings(p_tag_id uuid,p_interval_min int,p_schedules jsonb) returns boolean
language plpgsql security definer set search_path='' as $$
declare e jsonb;
begin
 if p_interval_min is null or p_interval_min not between 1 and 59 or p_schedules is null or jsonb_typeof(p_schedules)<>'array' then
  raise exception using errcode='22023',message='Lịch hoặc chu kỳ không hợp lệ';
 end if;
 if jsonb_array_length(p_schedules)>8 then raise exception using errcode='22023',message='Tối đa 8 mốc lịch'; end if;
 for e in select value from jsonb_array_elements(p_schedules) loop
  if jsonb_typeof(e)<>'object' or not (e ?& array['days_mask','minute']) or e-array['days_mask','minute']<>'{}' or
    jsonb_typeof(e->'days_mask')<>'number' or jsonb_typeof(e->'minute')<>'number' or
    e->>'days_mask' !~ '^[1-9][0-9]{0,2}$' or e->>'minute' !~ '^(0|[1-9][0-9]{0,3})$' then
   raise exception using errcode='22023',message='Mốc lịch không hợp lệ';
  end if;
  if (e->>'days_mask')::int>127 or (e->>'minute')::int>1439 then
   raise exception using errcode='22023',message='Mốc lịch ngoài giới hạn';
  end if;
 end loop;
 perform cq4_private.lock_vehicle(p_tag_id,auth.uid());
 update public.cq_vehicles set interval_min=p_interval_min,schedules=p_schedules,revision=revision+1
  where tag_id=p_tag_id and (interval_min,schedules) is distinct from (p_interval_min,p_schedules);
 return true;
end $$;
create function public.cqv_request(p_tag_id uuid,p_action text) returns bigint
language plpgsql security definer set search_path='' as $$
declare id bigint;
begin
 if p_action is null or p_action not in ('start','cancel') then raise exception using errcode='22023',message='Lệnh không hợp lệ'; end if;
 perform cq4_private.lock_vehicle(p_tag_id,auth.uid());
 update public.cq_vehicles set request_id=request_id+1,request_action=p_action,
  request_expires_at=clock_timestamp()+interval '15 minutes',request_ack_at=null where tag_id=p_tag_id
  and request_id<4294967295 returning request_id into id;
 if id is null then raise exception using errcode='22023',message='Hết mã lệnh'; end if;
 return id;
end $$;

create function public.cqv_rename(p_tag_id uuid,p_name text) returns boolean
language plpgsql security definer set search_path='' as $$
begin
 if p_name is null or length(btrim(p_name)) not between 1 and 64 then
  raise exception using errcode='22023',message='Tên hộp không hợp lệ';
 end if;
 perform cq4_private.lock_vehicle(p_tag_id,auth.uid());
 update public.cq_tags set name=btrim(p_name) where id=p_tag_id;
 return true;
end $$;

create function cq4_private.u32le(p bytea,n int) returns bigint language sql immutable strict set search_path='' as $$
 select get_byte(p,n)::bigint | (get_byte(p,n+1)::bigint<<8) | (get_byte(p,n+2)::bigint<<16) | (get_byte(p,n+3)::bigint<<24)
$$;
create function public.cqv_key(p_device text,p_generation int) returns jsonb
language sql stable security definer set search_path='' as $$
 select coalesce((select jsonb_build_object('public_key',encode(d.public_key,'hex'))
  from public.cq_devices d join public.cq3_links l on l.device_id=d.device_id
  join public.cq_tags t on t.id=l.tag_id and t.owner_id=l.owner_id join public.cq_vehicles v on v.tag_id=t.id
  where encode(d.device_id,'hex')=p_device and l.generation=p_generation
   and not l.revoked and d.disabled_at is null and t.revoked_at is null and t.kind='vehicle'),jsonb_build_object('error','not_found'))
$$;
create function public.cqv_ingest(p_device text,p_public_key text,p_report text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
 raw bytea; did bytea; digest bytea; previous bytea; gen int; b bigint; s bigint; r bigint; k int; flags int; mv int;
 lat bigint; lng bigint; fixed bigint; ref bigint; stamp timestamptz:=clock_timestamp(); fixstamp timestamptz;
 vid uuid; v public.cq_vehicles; row_data jsonb; keyhex text:=repeat('0',32); monitor_state int:=0;
 sched text; action text:='N'; rid bigint:=0; ttl int:=0; e_now bigint;
begin
 if p_device is null or p_device !~ '^[0-9a-f]{64}$' or length(p_device)<>64 or
    p_public_key is null or p_public_key !~ '^04[0-9a-f]{128}$' or length(p_public_key)<>130 or
    p_report is null or p_report !~ '^43515431[0-9a-f]{72}$' or length(p_report)<>80 then
  return jsonb_build_object('error','invalid_request');
 end if;
 raw:=decode(p_report,'hex'); did:=decode(p_device,'hex'); digest:=sha256(raw);
 if get_byte(raw,4)>127 then return jsonb_build_object('error','invalid_request'); end if;
 gen:=(get_byte(raw,4)<<24)|(get_byte(raw,5)<<16)|(get_byte(raw,6)<<8)|get_byte(raw,7);
 b:=cq4_private.u32le(raw,8); s:=cq4_private.u32le(raw,12); r:=cq4_private.u32le(raw,16);
 k:=get_byte(raw,20); flags:=get_byte(raw,21); mv:=get_byte(raw,22)+256*get_byte(raw,23);
 lat:=cq4_private.u32le(raw,24); if lat>=2147483648 then lat:=lat-4294967296; end if;
 lng:=cq4_private.u32le(raw,28); if lng>=2147483648 then lng:=lng-4294967296; end if;
 fixed:=cq4_private.u32le(raw,32); ref:=cq4_private.u32le(raw,36);
 e_now:=floor(extract(epoch from stamp));
 if gen=0 or b=0 or s=0 or k>8 or (mv<>0 and mv not between 2500 and 4500) or
    (flags&4<>0 and flags&2=0) or (flags&8<>0 and flags&16=0) or
    (k=0 and ref<>0) or (k>0 and ref=0) or
    (flags&1=0 and (lat<>0 or lng<>0 or fixed<>0)) or
    (flags&1=1 and (abs(lat)>900000000 or abs(lng)>1800000000 or fixed<1704067200 or fixed>e_now+300)) then
  return jsonb_build_object('error','invalid_request');
 end if;
 -- Claim/reset and ingest lock the actual registry row before reading active ownership.
 perform 1 from public.cq_devices where device_id=did and public_key=decode(p_public_key,'hex') and disabled_at is null for update;
 if not found then return jsonb_build_object('error','not_found'); end if;
 select t.id into vid from public.cq3_links l join public.cq_tags t on t.id=l.tag_id and t.owner_id=l.owner_id
  where l.device_id=did and l.generation=gen and not l.revoked and t.revoked_at is null and t.kind='vehicle' for update of t;
 if not found then return jsonb_build_object('error','not_found'); end if;
 select * into v from public.cq_vehicles where tag_id=vid for update;
 if not found then return jsonb_build_object('error','not_found'); end if;
 if r>v.revision then return jsonb_build_object('error','invalid_request'); end if;
 select wire_hash into previous from public.cq_vehicle_events where tag_id=vid and boot=b and seq=s;
 if found then
  if previous=digest then return jsonb_build_object('duplicate',true); end if;
  return jsonb_build_object('error','report_conflict');
 end if;
 if (b,s)<=((v.status->>'boot')::bigint,(v.status->>'seq')::bigint) then
  return jsonb_build_object('error','report_conflict');
 end if;
 fixstamp:=case when flags&1=1 then to_timestamp(fixed) end;
 insert into public.cq_vehicle_events values(vid,b,s,k,flags,nullif(mv,0),
  case when fixstamp is not null then lat/10000000.0 end,case when fixstamp is not null then lng/10000000.0 end,
  fixstamp,ref,stamp,digest)
 returning to_jsonb(cq_vehicle_events)-'wire_hash' into row_data;
 update public.cq_vehicles set status=row_data,applied_revision=greatest(applied_revision,r),
  last_fix=case when fixstamp is not null and (last_fix is null or (last_fix->>'fix_at')::timestamptz<=fixstamp) then row_data else last_fix end,
  request_ack_at=case when ref=request_id and request_ack_at is null and
    (k=4 and request_action='start' or k=6 and request_action='cancel') then stamp else request_ack_at end
  where tag_id=vid returning * into v;
 if v.monitor_id is not null then
  monitor_state:=1;
  if v.monitor_ready then
   select encode(monitor_key,'hex') into keyhex from cq4_private.monitors where tag_id=v.monitor_id;
   if keyhex is not null and keyhex<>repeat('0',32) then monitor_state:=2; else keyhex:=repeat('0',32); end if;
  end if;
 end if;
 select coalesce(string_agg((e->>'days_mask')||':'||(e->>'minute'),',' order by n),'-') into sched
  from jsonb_array_elements(v.schedules) with ordinality as j(e,n);
 if v.request_ack_at is null and v.request_expires_at>stamp then
  action:=case v.request_action when 'start' then 'S' when 'cancel' then 'C' else 'N' end;
  ttl:=least(900,ceil(extract(epoch from (v.request_expires_at-stamp)))::int);
  rid:=v.request_id;
 end if;
 return jsonb_build_object('reply',concat_ws('|','CQV1',e_now,v.revision,monitor_state,keyhex,v.interval_min,sched,action,rid,ttl));
end $$;

revoke all on all functions in schema cq4_private from public,anon,authenticated,service_role;
revoke all on function public.cqv_claim(text,uuid,text,int,text,text),public.cqv_key(text,int),public.cqv_ingest(text,text,text),
 public.cqv_monitor_snapshot(uuid,uuid),public.cqv_monitor_commit(uuid,uuid,text),public.cqv_monitor_context(uuid),
 public.cqv_set_monitor(uuid,uuid),public.cqv_settings(uuid,int,jsonb),public.cqv_request(uuid,text),public.cqv_rename(uuid,text)
 from public,anon,authenticated,service_role;
grant execute on function public.cqv_claim(text,uuid,text,int,text,text),public.cqv_key(text,int),public.cqv_ingest(text,text,text),
 public.cqv_monitor_snapshot(uuid,uuid),public.cqv_monitor_commit(uuid,uuid,text) to service_role;
grant execute on function public.cqv_monitor_context(uuid), public.cqv_set_monitor(uuid,uuid),
 public.cqv_settings(uuid,int,jsonb),public.cqv_request(uuid,text),public.cqv_rename(uuid,text) to authenticated;
commit;
