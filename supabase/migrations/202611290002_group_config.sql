begin;
alter table public.cq_tags
 add column desired_version bigint not null default 1 check(desired_version > 0),
 add column applied_version bigint check(applied_version between 1 and desired_version);
-- An account may request a policy but cannot acknowledge it as hardware.
create function public.cq_queue_group_policy() returns trigger language plpgsql security definer set search_path='' as $$
begin
 update public.cq_tags set desired_version=desired_version+1 where owner_id=new.owner_id and group_id=new.id;
 return new;
end $$;
revoke all on function public.cq_queue_group_policy() from public,anon,authenticated;
create trigger cq_enabled_change after update of enabled on public.cq_groups for each row when(old.enabled is distinct from new.enabled) execute function public.cq_queue_group_policy();
create function public.cq_queue_move() returns trigger language plpgsql set search_path='' as $$
begin new.desired_version=old.desired_version+1;return new;end $$;
revoke all on function public.cq_queue_move() from public,anon,authenticated;
create trigger cq_tag_move before update of group_id on public.cq_tags for each row when(old.group_id is distinct from new.group_id) execute function public.cq_queue_move();
commit;
