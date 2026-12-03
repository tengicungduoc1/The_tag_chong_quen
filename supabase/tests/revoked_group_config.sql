-- Isolated transaction: revocation queues the surviving members, never an ACK.
begin;
insert into auth.users(id) values ('f0000000-0000-4000-8000-000000000001'), ('f0000000-0000-4000-8000-000000000002');
insert into public.cq_groups(id,owner_id,name) values
 ('f1000000-0000-4000-8000-000000000001','f0000000-0000-4000-8000-000000000001','Đi làm'),
 ('f1000000-0000-4000-8000-000000000002','f0000000-0000-4000-8000-000000000002','Nhóm khác');
insert into public.cq_tags(id,owner_id,group_id,name,applied_version) values
 ('f2000000-0000-4000-8000-000000000001','f0000000-0000-4000-8000-000000000001','f1000000-0000-4000-8000-000000000001','A',1),
 ('f2000000-0000-4000-8000-000000000002','f0000000-0000-4000-8000-000000000001','f1000000-0000-4000-8000-000000000001','B',1),
 ('f2000000-0000-4000-8000-000000000003','f0000000-0000-4000-8000-000000000001','f1000000-0000-4000-8000-000000000001','C',1),
 ('f2000000-0000-4000-8000-000000000004','f0000000-0000-4000-8000-000000000002','f1000000-0000-4000-8000-000000000002','D',1);
insert into public.cq_observations(owner_id,tag_id,observer_id,observed_at,state,report_id) values
 ('f0000000-0000-4000-8000-000000000001','f2000000-0000-4000-8000-000000000001','f2000000-0000-4000-8000-000000000003',now(),'seen','f3000000-0000-4000-8000-000000000001');
update public.cq_tags set revoked_at=now() where name in ('A','B');
update public.cq_tags set revoked_at=now() where revoked_at is not null;
do $$ begin
 if not exists (select from public.cq_tags where name='C' and desired_version=2 and applied_version=1) then
  raise exception 'Surviving member must be queued exactly once and keep its last ACK';
 end if;
 if (select count(*) from public.cq_tags where name in ('A','B','D') and desired_version=1)<>3 then
  raise exception 'Revoked or unrelated tags must not be queued';
 end if;
 if not exists (select from public.cq_observations where report_id='f3000000-0000-4000-8000-000000000001') then
  raise exception 'Revocation must preserve history';
 end if;
end $$;
set local role authenticated;
select set_config('request.jwt.claim.sub','f0000000-0000-4000-8000-000000000002',true);
do $$ begin
 if exists (select from public.cq_tags where name='C') then raise exception 'Cross-account read'; end if;
 begin
  update public.cq_tags set revoked_at=now() where name='D';
  raise exception 'Direct archive allowed';
 exception when insufficient_privilege then null;
 end;
end $$;
rollback;
