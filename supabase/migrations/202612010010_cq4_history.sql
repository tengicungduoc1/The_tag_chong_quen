begin;

-- Evidence has a device uptime and a cloud receipt, not a wall-clock observation time.
create table public.cq4_history (
 owner_id uuid not null,
 observer_id uuid not null,
 boot bigint not null check(boot between 1 and 4294967295),
 seq bigint not null check(seq between 1 and 4294967295),
 generation integer not null check(generation>0),
 config_version bigint not null check(config_version between 1 and 4294967295),
 uptime_ms bigint not null check(uptime_ms between 0 and 4294967295),
 membership_mask integer not null check(membership_mask between 3 and 65535),
 missing_mask integer not null check(missing_mask between 0 and 65535 and (missing_mask & ~membership_mask)=0),
 members jsonb not null,
 report text not null check(length(report)=184 and report ~ '^43515231[0-9a-f]{176}$'),
 received_at timestamptz not null default clock_timestamp(),
 primary key(owner_id,observer_id,boot,seq),
 foreign key(owner_id,observer_id) references public.cq_tags(owner_id,id) on delete cascade
);
create index cq4_history_recent on public.cq4_history(owner_id,received_at desc);
alter table public.cq4_history enable row level security;
revoke all on public.cq4_history from public,anon,authenticated,service_role;
grant select on public.cq4_history to authenticated;
create policy cq4_history_read on public.cq4_history for select to authenticated using(owner_id=(select auth.uid()));

-- Record only the slot map, not the capability or group key.
create table cq4_private.history_rosters (
 owner_id uuid not null,
 observer_id uuid not null,
 config_version bigint not null,
 membership integer not null,
 self_slot integer not null,
 members jsonb not null,
 primary key(owner_id,observer_id,config_version),
 foreign key(owner_id,observer_id) references public.cq_tags(owner_id,id) on delete cascade
);
revoke all on cq4_private.history_rosters from public,anon,authenticated,service_role;

create function cq4_private.history_le(p_bytes bytea,p_offset integer,p_size integer) returns bigint
language sql immutable strict set search_path='' as $$
 select bit_or(get_byte(p_bytes,p_offset+n)::bigint << (8*n)) from generate_series(0,p_size-1) as b(n)
$$;
revoke all on function cq4_private.history_le(bytea,integer,integer) from public,anon,authenticated,service_role;

create function cq4_private.remember_history_roster(p_owner uuid,p_tag_id uuid,p_version bigint,p_snapshot jsonb)
returns void language sql set search_path='' as $$
 insert into cq4_private.history_rosters
 select p_owner,p_tag_id,p_version,cq4_private.history_le(config,20,2),get_byte(config,22),p_snapshot->'members'
 from (select decode(p_snapshot->>'config','hex') as config) c
 where cq4_private.history_le(config,20,2)>=3
 on conflict do nothing
$$;
revoke all on function cq4_private.remember_history_roster(uuid,uuid,bigint,jsonb) from public,anon,authenticated,service_role;

-- Backfill only when the current recipe is known to have been applied.
do $$ begin
 perform cq4_private.remember_history_roster(t.owner_id,t.id,t.applied_version,cq4_private.snapshot(t.owner_id,t.id))
 from public.cq_tags t
 where t.ble_id is not null and t.revoked_at is null and t.applied_version=t.desired_version;
end $$;

create or replace function public.cq4_ack_commit(p_owner uuid,p_tag_id uuid,p_version bigint,p_config text) returns jsonb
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
 perform cq4_private.remember_history_roster(p_owner,p_tag_id,p_version,data);
 update public.cq_tags set applied_version=p_version where id=p_tag_id and applied_version is distinct from p_version;
 return jsonb_build_object('step','applied','version',p_version);
end $$;

create function public.cq4_history_key(p_owner uuid,p_tag_id uuid) returns jsonb
language sql stable security definer set search_path='' as $$
 select coalesce((
  select jsonb_build_object('public_key',encode(d.public_key,'hex'),'generation',l.generation)
  from public.cq_tags t join cq4_private.capabilities c on c.tag_id=t.id
  join public.cq3_links l on l.device_id=c.device_id and l.tag_id=t.id and l.owner_id=t.owner_id and not l.revoked
  join public.cq_devices d on d.device_id=l.device_id and d.disabled_at is null
  where t.id=p_tag_id and t.owner_id=p_owner and t.revoked_at is null and t.ble_id is not null
 ),jsonb_build_object('error','not_found'))
$$;

-- Only Edge may call this after WebCrypto verifies the exact report with p_public_key.
create function public.cq4_history_commit(p_owner uuid,p_tag_id uuid,p_public_key text,p_report text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
 raw bytea; identity jsonb; epoch integer; boot_id bigint; event_seq bigint; version bigint; uptime bigint;
 membership integer; missing integer; roster cq4_private.history_rosters;
 prior text; receipt timestamptz;
begin
 if p_report is null or length(p_report)<>184 or p_report !~ '^43515231[0-9a-f]{176}$' then
  return jsonb_build_object('error','invalid_request');
 end if;
 -- CQ4 moves, policy changes, revocations and ACKs synchronize on this tag row.
 -- The lock also serializes retries without rewriting the first signed row.
 perform 1 from public.cq_tags t
 where t.id=p_tag_id and t.owner_id=p_owner and t.revoked_at is null and t.ble_id is not null for no key update;
 if not found then return jsonb_build_object('error','not_found'); end if;
 identity:=public.cq4_history_key(p_owner,p_tag_id);
 if identity ? 'error' then return identity; end if;
 if identity->>'public_key' is distinct from p_public_key then return jsonb_build_object('error','invalid_proof'); end if;
 raw:=decode(p_report,'hex');
 epoch:=(identity->>'generation')::integer;
 if substring(raw from 5 for 4)<>int4send(epoch) then return jsonb_build_object('error','stale_generation'); end if;
 boot_id:=cq4_private.history_le(raw,8,4);
 event_seq:=cq4_private.history_le(raw,12,4);
 version:=cq4_private.history_le(raw,16,4);
 if boot_id=0 or event_seq=0 or version=0 then return jsonb_build_object('error','invalid_request'); end if;

 select h.report,h.received_at into prior,receipt from public.cq4_history h
 where (h.owner_id,h.observer_id,h.boot,h.seq)=(p_owner,p_tag_id,boot_id,event_seq);
 if found then
  -- Same authenticated body may have more than one valid ECDSA signature.
  if left(prior,56)<>left(p_report,56) then return jsonb_build_object('error','report_conflict'); end if;
  return jsonb_build_object('step','recorded','received_at',receipt);
 end if;

 select * into roster from cq4_private.history_rosters r
 where (r.owner_id,r.observer_id,r.config_version)=(p_owner,p_tag_id,version);
 if not found then return jsonb_build_object('error','stale_config'); end if;
 uptime:=cq4_private.history_le(raw,20,4);
 membership:=cq4_private.history_le(raw,24,2);
 missing:=cq4_private.history_le(raw,26,2);
 if membership<>roster.membership
  or (missing & ~membership)<>0 or (missing & (1 << roster.self_slot))<>0 then
  return jsonb_build_object('error','invalid_proof');
 end if;
 insert into public.cq4_history(owner_id,observer_id,boot,seq,generation,config_version,uptime_ms,membership_mask,missing_mask,members,report)
 values(p_owner,p_tag_id,boot_id,event_seq,epoch,version,uptime,membership,missing,roster.members,p_report)
 returning received_at into receipt;
 return jsonb_build_object('step','recorded','received_at',receipt);
end $$;

revoke all on function public.cq4_history_key(uuid,uuid),public.cq4_history_commit(uuid,uuid,text,text)
 from public,anon,authenticated,service_role;
grant execute on function public.cq4_history_key(uuid,uuid),public.cq4_history_commit(uuid,uuid,text,text) to service_role;

commit;
