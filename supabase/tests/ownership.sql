-- Run after migration in an isolated Supabase development database, as postgres.
-- All fixtures are rolled back. No network and no credentials required.
begin;
insert into auth.users(id) values ('b0000000-0000-4000-8000-000000000001'), ('b0000000-0000-4000-8000-000000000002');
set local role authenticated;
select set_config('request.jwt.claim.sub','b0000000-0000-4000-8000-000000000001',true);
insert into public.cq_groups(name) values ('Đi làm');
do $$ declare g uuid; begin
 if (select count(*) from public.cq_groups) <> 2 then raise exception 'Isolated default group + new group expected'; end if;
 select id into strict g from public.cq_groups where not is_default;
 perform public.cq_delete_group(g);
 if exists(select 1 from public.cq_groups where not is_default) then raise exception 'Group deletion failed'; end if;
 begin perform public.cq_delete_group((select id from public.cq_groups where is_default)); raise exception 'Deletion of default allowed'; exception when insufficient_privilege then null; end;
 begin insert into public.cq_tags(name) values ('Unknown'); raise exception 'Self-enrollment allowed'; exception when insufficient_privilege then null; end;
end $$;
reset role;
insert into public.cq_groups(id,owner_id,name) values ('c0000000-0000-4000-8000-000000000001','b0000000-0000-4000-8000-000000000001','Có thẻ');
insert into public.cq_tags(owner_id,group_id,name) values ('b0000000-0000-4000-8000-000000000001','c0000000-0000-4000-8000-000000000001','Túi');
set local role authenticated;
select set_config('request.jwt.claim.sub','b0000000-0000-4000-8000-000000000002',true);
do $$ begin
 if exists(select 1 from public.cq_tags) or exists(select 1 from public.cq_groups where not is_default) then raise exception 'Cross-account read'; end if;
 begin perform public.cq_delete_group('c0000000-0000-4000-8000-000000000001'); raise exception 'Cross-account delete'; exception when insufficient_privilege then null; end;
end $$;
select set_config('request.jwt.claim.sub','b0000000-0000-4000-8000-000000000001',true);
select public.cq_delete_group('c0000000-0000-4000-8000-000000000001');
do $$ begin if not exists (select 1 from public.cq_tags t join public.cq_groups g on g.id=t.group_id where g.is_default) then raise exception 'Tag not returned to default'; end if; end $$;
rollback;
