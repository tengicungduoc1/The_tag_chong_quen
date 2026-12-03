begin;
alter table public.cq_tags add column revoked_at timestamptz;

-- Immutable public enrollment identity; disable rather than delete to keep the generation fence.
create table public.cq_devices (
 device_id bytea primary key,
 public_key bytea not null check(octet_length(public_key)=65 and get_byte(public_key,0)=4),
 disabled_at timestamptz,
 check(device_id=sha256(public_key))
);
create table public.cq_claim_links (
 device_id bytea not null references public.cq_devices(device_id), generation integer not null check(generation>0),
 owner_id uuid not null, body bytea not null check(octet_length(body)=100),
 state text not null check(state in ('pending','active','revoked')),
 tag_id uuid unique references public.cq_tags(id) on delete set null,
 activated_at timestamptz check(activated_at is null or state<>'pending'),
 primary key(device_id,generation)
);
create unique index cq_claim_one_pending on public.cq_claim_links(device_id) where state='pending';
create unique index cq_claim_one_active on public.cq_claim_links(device_id) where state='active';
create table public.cq_claim_challenges (
 device_id bytea not null references public.cq_devices(device_id), owner_id uuid not null references auth.users(id) on delete cascade,
 body bytea not null check(octet_length(body)=100), issued_at timestamptz not null, expires_at timestamptz not null,
 primary key(device_id,owner_id)
);
-- PostgREST only receives these values through service-role RPCs, not table grants.
alter table public.cq_devices enable row level security;
alter table public.cq_claim_links enable row level security;
alter table public.cq_claim_challenges enable row level security;
revoke all on public.cq_devices,public.cq_claim_links,public.cq_claim_challenges from public,anon,authenticated,service_role;

create function public.cq_claim_key(p_device text) returns text language sql stable security definer set search_path='' as $$
 select encode(public_key,'hex') from public.cq_devices where device_id=decode(p_device,'hex') and disabled_at is null
$$;

-- Edge verifies device signatures before any proof/receipt RPC. Return only the stored body for subsequent server signing.
create function public.cq_claim(p_op text,p_owner uuid,p_device text default null,p_generation integer default null,
 p_entropy text default null,p_body text default null,p_tag_id uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 did bytea; body_bytes bytea; link public.cq_claim_links%rowtype; challenge public.cq_claim_challenges%rowtype;
 latest integer; tag uuid; ts timestamptz;
begin
 if p_owner is null or p_op is null or p_op not in ('begin','proof','finish','ack','remove') then
  return jsonb_build_object('error','invalid_request');
 end if;
 -- Lock the same device row for issuance, settlement, supersession and app removal.
 if p_op='remove' then
  select device_id into did from public.cq_claim_links where tag_id=p_tag_id and owner_id=p_owner;
  if not found then return jsonb_build_object('error','not_found'); end if;
  perform 1 from public.cq_devices where device_id=did for update;
  update public.cq_claim_links set state='revoked' where tag_id=p_tag_id and owner_id=p_owner and state='active';
  update public.cq_tags set revoked_at=clock_timestamp() where id=p_tag_id and owner_id=p_owner and revoked_at is null;
  return jsonb_build_object('step','removed');
 end if;
 if p_device is null or p_device !~ '^[0-9a-f]{64}$' or p_generation is null or p_generation<1 then
  return jsonb_build_object('error','invalid_request');
 end if;
 did:=decode(p_device,'hex');
 perform 1 from public.cq_devices where device_id=did and disabled_at is null for update;
 if not found then return jsonb_build_object('error','unprovisioned'); end if;
 ts:=clock_timestamp();
 select * into link from public.cq_claim_links where device_id=did and generation=p_generation;
 select max(generation) into latest from public.cq_claim_links where device_id=did;

 -- Once a higher proof is accepted, old proofs/receipts cannot re-open a link.
 -- A previously active tag stays in inventory until the new generation settles.
 if p_generation<latest or link.state='revoked' or (link.state='active' and link.tag_id is null) then
  return jsonb_build_object('error','stale_generation');
 end if;
 if link.device_id is not null and link.owner_id<>p_owner then
  return jsonb_build_object('error','claim_conflict');
 end if;
 if p_op='begin' then
  if link.device_id is not null then
   return jsonb_build_object('step',case when link.state='pending' then 'ticket' else 'commit' end,'body',encode(link.body,'hex'));
  end if;
  if p_entropy is null or p_entropy !~ '^[0-9a-f]{128}$' then return jsonb_build_object('error','invalid_request'); end if;
  -- ponytail: one live challenge per owner/device with a short cooldown. Add per-account/IP quotas if abuse warrants them.
  select * into challenge from public.cq_claim_challenges where device_id=did and owner_id=p_owner;
  if challenge.expires_at>ts and challenge.issued_at>ts-interval '1 second' then
   return jsonb_build_object('error','rate_limited');
  end if;
  body_bytes:=did||int4send(p_generation)||decode(p_entropy,'hex');
  insert into public.cq_claim_challenges(device_id,owner_id,body,issued_at,expires_at)
   values(did,p_owner,body_bytes,ts,ts+interval '60 seconds')
   on conflict(device_id,owner_id) do update set body=excluded.body,issued_at=excluded.issued_at,expires_at=excluded.expires_at;
  return jsonb_build_object('step','challenge','body',encode(body_bytes,'hex'));
 end if;

 if p_body is null or p_body !~ '^[0-9a-f]{200}$' then return jsonb_build_object('error','invalid_request'); end if;
 body_bytes:=decode(p_body,'hex');
 if substring(body_bytes from 1 for 36)<>did||int4send(p_generation) then
  return jsonb_build_object('error','invalid_request');
 end if;
 if p_op='proof' then
  if link.device_id is not null then
   if link.body<>body_bytes then return jsonb_build_object('error','invalid_proof'); end if;
  else
   select * into challenge from public.cq_claim_challenges where device_id=did and owner_id=p_owner;
   if challenge.body is distinct from body_bytes then return jsonb_build_object('error','invalid_proof'); end if;
   if challenge.expires_at<=ts then return jsonb_build_object('error','challenge_expired'); end if;
   delete from public.cq_claim_challenges where device_id=did and owner_id=p_owner;
   update public.cq_claim_links set state='revoked' where device_id=did and state='pending';
   insert into public.cq_claim_links(device_id,generation,owner_id,body,state)
    values(did,p_generation,p_owner,body_bytes,'pending');
  end if;
  return jsonb_build_object('step','ticket','body',encode(body_bytes,'hex'));
 end if;

 if link.device_id is null then return jsonb_build_object('error','claim_conflict'); end if;
 if link.body<>body_bytes then return jsonb_build_object('error','invalid_proof'); end if;
 if p_op='ack' then
  if link.state<>'active' then return jsonb_build_object('error','claim_conflict'); end if;
  update public.cq_claim_links set activated_at=ts where device_id=did and generation=p_generation and activated_at is null;
  return jsonb_build_object('step','linked');
 end if;
 if link.state='pending' then
  update public.cq_tags set revoked_at=ts where revoked_at is null and id in
   (select tag_id from public.cq_claim_links where device_id=did and state='active');
  update public.cq_claim_links set state='revoked' where device_id=did and state='active';
  insert into public.cq_tags(owner_id,group_id,name) values
   (p_owner,(select id from public.cq_groups where owner_id=p_owner and is_default),'Thẻ mới') returning id into tag;
  update public.cq_claim_links set state='active',tag_id=tag where device_id=did and generation=p_generation;
 end if;
 return jsonb_build_object('step','commit','body',encode(body_bytes,'hex'));
end $$;
revoke all on function public.cq_claim_key(text),public.cq_claim(text,uuid,text,integer,text,text,uuid) from public,anon,authenticated;
grant execute on function public.cq_claim_key(text),public.cq_claim(text,uuid,text,integer,text,text,uuid) to service_role;
commit;
