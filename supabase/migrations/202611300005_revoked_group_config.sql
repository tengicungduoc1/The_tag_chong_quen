begin;

create function public.cq_queue_after_revoke() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 with affected as (
  select distinct o.owner_id, o.group_id
  from old_tags o join new_tags n using(id)
  where o.revoked_at is null and n.revoked_at is not null
 )
 update public.cq_tags t
 set desired_version=t.desired_version+1
 from affected a join public.cq_groups g on (g.owner_id,g.id)=(a.owner_id,a.group_id)
 where (t.owner_id,t.group_id)=(a.owner_id,a.group_id)
  and not g.is_default and t.revoked_at is null;
 return null;
end $$;
revoke all on function public.cq_queue_after_revoke() from public,anon,authenticated,service_role;
-- Transition rows coalesce multiple revocations. The version update also fires this
-- statement trigger; skip the nested invocation before issuing another update.
create trigger cq_revoke_membership after update on public.cq_tags
referencing old table as old_tags new table as new_tags for each statement
when (pg_trigger_depth()=0) execute function public.cq_queue_after_revoke();

commit;
