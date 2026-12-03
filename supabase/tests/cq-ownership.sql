-- Isolated database, after migrations. SQL sees only Edge-verified payloads; matching
-- P-256 signatures are checked separately by the Edge test with ephemeral keys.
begin;
insert into auth.users(id) values ('e0000000-0000-4000-8000-000000000001'), ('e0000000-0000-4000-8000-000000000002');
-- Public SEC1 P-256 base point; intentionally no private key or device secret.
with usb(public_key) as (values (decode(
 '046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5', 'hex')))
insert into public.cq_devices(device_id,public_key) select sha256(public_key),public_key from usb;
create function pg_temp.claim(op text, owner_id uuid, device text, gen integer, body text) returns jsonb
language sql as $$ select public.cq_claim(op,owner_id,device,gen,substr(body,73),body) $$;
set local role service_role;
do $$
declare
 a uuid := 'e0000000-0000-4000-8000-000000000001';
 b uuid := 'e0000000-0000-4000-8000-000000000002';
 d text := encode(sha256(decode('046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5', 'hex')), 'hex');
 a1 text := d || '00000001' || repeat('a1',64);
 b1 text := d || '00000001' || repeat('b1',64);
begin
 assert public.cq_claim_key(d) is not null;
 assert public.cq_claim_key(repeat('00',32)) is null;
 assert pg_temp.claim('begin',a,d,1,a1) = jsonb_build_object('step','challenge','body',a1);
 assert pg_temp.claim('begin',a,d,1,d || '00000001' || repeat('cc',64))->>'error' = 'rate_limited';
 assert pg_temp.claim('proof',a,d,1,d || '00000001' || repeat('cc',64))->>'error' = 'invalid_proof';
 assert pg_temp.claim('begin',b,d,1,b1)->>'step' = 'challenge';
 assert pg_temp.claim('proof',b,d,1,a1)->>'error' = 'invalid_proof';
 assert pg_temp.claim('proof',a,d,1,a1)->>'step' = 'ticket';
 assert pg_temp.claim('proof',b,d,1,b1)->>'error' = 'claim_conflict';
 assert pg_temp.claim('begin',b,d,1,b1)->>'error' = 'claim_conflict';
 assert pg_temp.claim('begin',a,d,1,b1) = jsonb_build_object('step','ticket','body',a1);
end $$;
reset role;
-- Move beyond the issuance cooldown without depending on delays or machine speed.
update public.cq_claim_challenges set issued_at=clock_timestamp()-interval '2 seconds';
set local role service_role;
do $$
declare
 a uuid := 'e0000000-0000-4000-8000-000000000001';
 b uuid := 'e0000000-0000-4000-8000-000000000002';
 d text := encode(sha256(decode('046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5', 'hex')), 'hex');
 a1 text := d || '00000001' || repeat('a1',64);
 a2 text := d || '00000002' || repeat('a2',64);
 b2 text := d || '00000002' || repeat('b2',64);
 b3 text := d || '00000003' || repeat('b3',64);
begin
 assert pg_temp.claim('begin',b,d,2,b2)->>'step' = 'challenge';
 assert pg_temp.claim('finish',b,d,2,b2)->>'error' = 'claim_conflict';
 assert pg_temp.claim('begin',a,d,1,a1)->>'step' = 'ticket';
 assert pg_temp.claim('proof',b,d,2,b2)->>'step' = 'ticket';
 assert pg_temp.claim('finish',a,d,1,a1)->>'error' = 'stale_generation';
 assert pg_temp.claim('ack',b,d,2,b2)->>'error' = 'claim_conflict';
 assert pg_temp.claim('finish',b,d,2,b2)->>'step' = 'commit';
 assert pg_temp.claim('finish',b,d,2,b2)->>'step' = 'commit';
 assert pg_temp.claim('begin',b,d,2,a2) = jsonb_build_object('step','commit','body',b2);
 assert pg_temp.claim('proof',b,d,2,b2)->>'step' = 'ticket';
 assert pg_temp.claim('ack',a,d,2,b2)->>'error' = 'claim_conflict';
 assert pg_temp.claim('begin',b,d,3,b3)->>'step' = 'challenge';
end $$;
reset role;
-- Expire a challenge without sleeping. An accepted proof must remain recoverable.
update public.cq_claim_challenges set expires_at = clock_timestamp() - interval '1 second';
do $$
declare
 a uuid := 'e0000000-0000-4000-8000-000000000001';
 b uuid := 'e0000000-0000-4000-8000-000000000002';
 d text := (select encode(device_id,'hex') from public.cq_devices);
 b2 text := d || '00000002' || repeat('b2',64);
 b3 text := d || '00000003' || repeat('b3',64);
 a3 text := d || '00000003' || repeat('a3',64);
 old_id uuid;
 observer_id uuid;
begin
 assert pg_temp.claim('proof',b,d,3,b3)->>'error' = 'challenge_expired';
 assert pg_temp.claim('finish',b,d,2,b2)->>'step' = 'commit';
 assert not exists (select 1 from public.cq_claim_links where device_id=decode(d,'hex') and generation=2 and activated_at is not null);
 assert pg_temp.claim('ack',b,d,2,b2)->>'step' = 'linked';
 assert pg_temp.claim('ack',b,d,2,b2)->>'step' = 'linked';
 assert exists (select 1 from public.cq_claim_links where device_id=decode(d,'hex') and generation=2 and activated_at is not null);
 select id into strict old_id from public.cq_tags where owner_id=b;
 update public.cq_tags set name='Ví cũ' where id=old_id;
 insert into public.cq_tags(owner_id,group_id,name) select b,id,'Thẻ quan sát' from public.cq_groups where owner_id=b and is_default returning id into observer_id;
 insert into public.cq_observations(owner_id,tag_id,observer_id,observed_at,state,report_id)
 values(b,old_id,observer_id,now(),'seen',gen_random_uuid());
 assert pg_temp.claim('begin',a,d,3,a3)->>'step' = 'challenge';
 assert pg_temp.claim('proof',a,d,3,a3)->>'step' = 'ticket';
 assert (select revoked_at is null from public.cq_tags where id=old_id);
 assert pg_temp.claim('finish',a,d,3,a3)->>'step' = 'commit';
 assert pg_temp.claim('ack',a,d,3,a3)->>'step' = 'linked';
 assert pg_temp.claim('ack',b,d,2,b2)->>'error' = 'stale_generation';
 assert (select revoked_at is not null and owner_id=b and name='Ví cũ' from public.cq_tags where id=old_id);
 assert (select count(*) from public.cq_observations where tag_id=old_id) = 1;
 assert (select count(*) from public.cq_tags where owner_id=a and revoked_at is null) = 1;
 assert public.cq_claim('remove',b,p_tag_id => (select id from public.cq_tags where owner_id=a))->>'error' = 'not_found';
 assert public.cq_claim('remove',a,p_tag_id => (select id from public.cq_tags where owner_id=a))->>'step' = 'removed';
 assert public.cq_claim('remove',a,p_tag_id => (select id from public.cq_tags where owner_id=a))->>'step' = 'removed';
 assert pg_temp.claim('begin',a,d,3,a3)->>'error' = 'stale_generation';
 assert pg_temp.claim('finish',a,d,3,a3)->>'error' = 'stale_generation';
end $$;
set local role authenticated;
select set_config('request.jwt.claim.sub','e0000000-0000-4000-8000-000000000002',true);
do $$ begin
 assert exists(select 1 from public.cq_tags where revoked_at is not null and name='Ví cũ');
 assert not exists(select 1 from public.cq_tags where owner_id='e0000000-0000-4000-8000-000000000001');
 begin perform public.cq_claim_key(repeat('00',32)); raise exception 'client read private registry'; exception when insufficient_privilege then null; end;
 begin perform public.cq_claim('ack',null); raise exception 'client called claim'; exception when insufficient_privilege then null; end;
 begin perform public.cq_claim('remove',null); raise exception 'client called archive'; exception when insufficient_privilege then null; end;
 begin update public.cq_tags set revoked_at=now(); raise exception 'client can archive directly'; exception when insufficient_privilege then null; end;
end $$;
rollback;
