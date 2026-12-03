begin;
insert into auth.users(id) values ('e0000000-0000-4000-8000-000000000001'),('e0000000-0000-4000-8000-000000000002');
insert into public.cq_groups(id,owner_id,name) values
 ('e1000000-0000-4000-8000-000000000001','e0000000-0000-4000-8000-000000000001','Nhóm A'),
 ('e1000000-0000-4000-8000-000000000002','e0000000-0000-4000-8000-000000000001','Nhóm B'),
 ('e1000000-0000-4000-8000-000000000003','e0000000-0000-4000-8000-000000000002','Nhóm khác');
insert into public.cq_tags(id,owner_id,name,group_id,revoked_at) values
 ('e2000000-0000-4000-8000-000000000001','e0000000-0000-4000-8000-000000000001','Ví','e1000000-0000-4000-8000-000000000001',null),
 ('e2000000-0000-4000-8000-000000000002','e0000000-0000-4000-8000-000000000001','Chìa khóa','e1000000-0000-4000-8000-000000000001',null),
 ('e2000000-0000-4000-8000-000000000003','e0000000-0000-4000-8000-000000000001','Ba lô','e1000000-0000-4000-8000-000000000002',null),
 ('e2000000-0000-4000-8000-000000000004','e0000000-0000-4000-8000-000000000001','Thẻ đã gỡ','e1000000-0000-4000-8000-000000000002',now());
set local role authenticated;
select set_config('request.jwt.claim.sub','e0000000-0000-4000-8000-000000000001',true);
select public.cq_edit_tag('e2000000-0000-4000-8000-000000000001',' Ví da ','e1000000-0000-4000-8000-000000000001');
do $$ begin
 if not exists(select from public.cq_tags where name='Ví da' and desired_version=1) then raise exception 'rename is metadata only'; end if;
 begin perform public.cq_edit_tag('e2000000-0000-4000-8000-000000000001','Ví','e1000000-0000-4000-8000-000000000003'); raise exception 'moved across owners'; exception when insufficient_privilege then null; end;
 begin perform public.cq_edit_tag('e2000000-0000-4000-8000-000000000004','Ví','e1000000-0000-4000-8000-000000000002'); raise exception 'edited archived tag'; exception when insufficient_privilege then null; end;
end $$;
select public.cq_edit_tag('e2000000-0000-4000-8000-000000000001','Ví da','e1000000-0000-4000-8000-000000000002');
select public.cq_edit_tag('e2000000-0000-4000-8000-000000000001','Ví da','e1000000-0000-4000-8000-000000000002');
do $$ begin
 if (select count(*) from public.cq_tags where revoked_at is null and desired_version=2 and applied_version is null)<>3 then raise exception 'both active memberships must advance once'; end if;
 if not exists(select from public.cq_tags where name='Ví da' and group_id='e1000000-0000-4000-8000-000000000002') then raise exception 'move not saved'; end if;
 if not exists(select from public.cq_tags where revoked_at is not null and desired_version=1) then raise exception 'archive version must remain unchanged'; end if;
end $$;
select public.cq_edit_tag_appearance('e2000000-0000-4000-8000-000000000001','Ví da','e1000000-0000-4000-8000-000000000002','wallet','blue');
do $$ begin
 if not exists (select from public.cq_tags where name='Ví da' and icon='wallet' and color='blue' and desired_version=2) then
  raise exception 'Appearance alone must not queue a firmware write';
 end if;
 begin perform public.cq_edit_tag_appearance('e2000000-0000-4000-8000-000000000001','Không lưu','e1000000-0000-4000-8000-000000000002','wallet','invalid'); raise exception 'accepted unsupported color'; exception when check_violation then null; end;
 if exists (select from public.cq_tags where name='Không lưu') then raise exception 'Invalid appearance partially changed the tag'; end if;
end $$;
select set_config('request.jwt.claim.sub','e0000000-0000-4000-8000-000000000002',true);
do $$ begin
 begin perform public.cq_edit_tag_appearance('e2000000-0000-4000-8000-000000000001','Không lưu','e1000000-0000-4000-8000-000000000003','wallet','blue'); raise exception 'edited another account'; exception when insufficient_privilege then null; end;
end $$;
select set_config('request.jwt.claim.sub','e0000000-0000-4000-8000-000000000001',true);
reset role;
insert into public.cq_tags(owner_id,name,group_id)
select 'e0000000-0000-4000-8000-000000000001','Thẻ giới hạn','e1000000-0000-4000-8000-000000000002' from generate_series(1,14);
set local role authenticated;
do $$ begin
 begin perform public.cq_edit_tag('e2000000-0000-4000-8000-000000000002','Chìa khóa','e1000000-0000-4000-8000-000000000002'); raise exception 'accepted 17 members'; exception when check_violation then null; end;
end $$;
rollback;
