-- Isolated test DB only; no live hardware. Firmware receipts are deliberately not fabricated.
begin;
insert into auth.users(id) values ('d0000000-0000-4000-8000-000000000001');
insert into public.cq_groups(id,owner_id,name) values ('d1000000-0000-4000-8000-000000000001','d0000000-0000-4000-8000-000000000001','Đi làm');
insert into public.cq_tags(owner_id,group_id,name) values ('d0000000-0000-4000-8000-000000000001','d1000000-0000-4000-8000-000000000001','Ví');
set local role authenticated;
select set_config('request.jwt.claim.sub','d0000000-0000-4000-8000-000000000001',true);
update public.cq_groups set enabled=true where not is_default;
update public.cq_groups set enabled=true where not is_default;
do $$ begin
 if not exists(select 1 from public.cq_tags where desired_version=2 and applied_version is null) then raise exception 'One actual change must advance desired version once, not acknowledge hardware';end if;
 begin update public.cq_tags set applied_version=2;raise exception 'Client set hardware receipt';exception when insufficient_privilege then null;end;
end $$;
select public.cq_delete_group('d1000000-0000-4000-8000-000000000001');
do $$ begin if not exists(select 1 from public.cq_tags where desired_version=3 and applied_version is null) then raise exception 'Moving to default must queue a new version';end if;end $$;
rollback;
