begin;

alter table public.cq_vehicle_events add column wifi_accuracy_m smallint check (
 wifi_accuracy_m is null or (wifi_accuracy_m between 1 and 150 and kind in (2,5,7)
  and flags&1=1 and lat is not null and lng is not null and fix_at is not null)
);
grant select(wifi_accuracy_m) on public.cq_vehicle_events to authenticated;

-- Keep only one replay fence and the last charged slot per physical identity, never AP data.
create table cq4_private.vehicle_wifi_scans (
 device_id bytea primary key references public.cq_devices(device_id) on delete cascade,
 generation int not null check(generation>0),
 boot bigint not null check(boot between 1 and 4294967295),
 seq bigint not null check(seq between 1 and 4294967295),
 last_allowed_at timestamptz not null
);
alter table cq4_private.vehicle_wifi_scans enable row level security;
revoke all on cq4_private.vehicle_wifi_scans from public,anon,authenticated,service_role;

create function public.cqv_scan_allow(p_device text,p_public_key text,p_generation int,p_boot bigint,p_seq bigint) returns jsonb
language plpgsql security definer set search_path='' as $$
declare did bytea; previous cq4_private.vehicle_wifi_scans; stamp timestamptz; allowed boolean;
begin
 if p_device is null or p_device !~ '^[0-9a-f]{64}$' or length(p_device)<>64 or
    p_public_key is null or p_public_key !~ '^04[0-9a-f]{128}$' or length(p_public_key)<>130 or
    p_generation is null or p_generation<1 or p_boot is null or p_boot not between 1 and 4294967295 or
    p_seq is null or p_seq not between 1 and 4294967295 then
  return jsonb_build_object('error','invalid_request');
 end if;
 did:=decode(p_device,'hex');
 -- Same registry/tag lock order as ingest. Claim, removal and disable serialize on this device.
 perform 1 from public.cq_devices where device_id=did and public_key=decode(p_public_key,'hex') and disabled_at is null for update;
 if not found then return jsonb_build_object('error','not_found'); end if;
 perform 1 from public.cq3_links l join public.cq_tags t on t.id=l.tag_id and t.owner_id=l.owner_id
  join public.cq_vehicles v on v.tag_id=t.id
  where l.device_id=did and l.generation=p_generation and not l.revoked and t.revoked_at is null and t.kind='vehicle' for update of t;
 if not found then return jsonb_build_object('error','not_found'); end if;
 select * into previous from cq4_private.vehicle_wifi_scans where device_id=did;
 if found and (p_generation,p_boot,p_seq)<=(previous.generation,previous.boot,previous.seq) then
  return jsonb_build_object('allowed',false);
 end if;
 stamp:=clock_timestamp();
 allowed:=previous.last_allowed_at is null or previous.last_allowed_at<=stamp-interval '30 seconds';
 -- Rate-denied scans still advance the fence; an old observation must not age into a new fix.
 insert into cq4_private.vehicle_wifi_scans(device_id,generation,boot,seq,last_allowed_at)
  values(did,p_generation,p_boot,p_seq,case when allowed then stamp else previous.last_allowed_at end)
  on conflict(device_id) do update set generation=excluded.generation,boot=excluded.boot,seq=excluded.seq,
   last_allowed_at=excluded.last_allowed_at;
 return jsonb_build_object('allowed',allowed);
end $$;

create function public.cqv_wifi_context(p_tag_id uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare context jsonb;
begin
 select jsonb_build_object('ble_id',t.ble_id,'token',encode(c.cap,'hex')) into context
 from public.cq_tags t join public.cq_vehicles v on v.tag_id=t.id
 join cq4_private.capabilities c on c.tag_id=t.id
 join public.cq3_links l on l.device_id=c.device_id and l.tag_id=t.id and l.owner_id=t.owner_id and not l.revoked
 join public.cq_devices d on d.device_id=l.device_id and d.disabled_at is null
 where t.id=p_tag_id and t.owner_id=auth.uid() and t.kind='vehicle' and t.revoked_at is null and t.ble_id is not null;
 if not found then raise exception using errcode='42501',message='Không có quyền với hộp xe'; end if;
 return context;
end $$;

-- Preserve 011 ingest semantics and grants; validate CQT2 and hash the original bytes.
create or replace function public.cqv_ingest(p_device text,p_public_key text,p_report text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
 raw bytea; did bytea; digest bytea; previous bytea; gen int; b bigint; s bigint; r bigint; k int; flags int; mv int;
 lat bigint; lng bigint; fixed bigint; ref bigint; stamp timestamptz:=clock_timestamp(); fixstamp timestamptz; radius smallint;
 vid uuid; v public.cq_vehicles; row_data jsonb; keyhex text:=repeat('0',32); monitor_state int:=0;
 sched text; action text:='N'; rid bigint:=0; ttl int:=0; e_now bigint;
begin
 if p_device is null or p_device !~ '^[0-9a-f]{64}$' or length(p_device)<>64 or
    p_public_key is null or p_public_key !~ '^04[0-9a-f]{128}$' or length(p_public_key)<>130 or
    p_report is null or not ((length(p_report)=80 and p_report ~ '^43515431[0-9a-f]{72}$') or
                            (length(p_report)=84 and p_report ~ '^43515432[0-9a-f]{76}$')) then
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
 if octet_length(raw)=42 then
  if flags&1=0 or k not in (2,5,7) or get_byte(raw,41)<>0 or get_byte(raw,40) not between 1 and 150 then
   return jsonb_build_object('error','invalid_request');
  end if;
  radius:=get_byte(raw,40);
 end if;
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
 insert into public.cq_vehicle_events(tag_id,boot,seq,kind,flags,battery_mv,lat,lng,fix_at,ref,received_at,wire_hash,wifi_accuracy_m)
 values(vid,b,s,k,flags,nullif(mv,0),
  case when fixstamp is not null then lat/10000000.0 end,case when fixstamp is not null then lng/10000000.0 end,
  fixstamp,ref,stamp,digest,radius)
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

revoke all on function public.cqv_scan_allow(text,text,int,bigint,bigint),public.cqv_wifi_context(uuid) from public,anon,authenticated,service_role;
grant execute on function public.cqv_scan_allow(text,text,int,bigint,bigint) to service_role;
grant execute on function public.cqv_wifi_context(uuid) to authenticated;
commit;
