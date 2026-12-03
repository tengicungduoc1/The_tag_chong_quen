begin;

create function public.cq_edit_tag(p_tag_id uuid,p_name text,p_group_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); previous uuid; current_group uuid; destination_default boolean;
 new_name text:=btrim(p_name);
begin
 if new_name is null or length(new_name) not between 1 and 64 or p_group_id is null then
  raise exception using errcode='22023',message='Tên hoặc nhóm không hợp lệ';
 end if;
 select t.group_id into previous from public.cq_tags t
  where t.id=p_tag_id and t.owner_id=uid and t.revoked_at is null;
 if not found then raise exception using errcode='42501',message='Không được sửa thẻ'; end if;
 -- Lock the affected groups first, consistently, so concurrent moves cannot overfill a group.
 perform g.id from public.cq_groups g where g.owner_id=uid and g.id in (previous,p_group_id)
  order by g.id for no key update;
 select g.is_default into destination_default from public.cq_groups g where g.owner_id=uid and g.id=p_group_id;
 if not found then raise exception using errcode='42501',message='Không được chuyển vào nhóm này'; end if;
 select t.group_id into current_group from public.cq_tags t
  where t.id=p_tag_id and t.owner_id=uid and t.revoked_at is null for update;
 if not found then raise exception using errcode='42501',message='Không được sửa thẻ'; end if;
 if current_group<>previous then raise exception using errcode='40001',message='Nhóm của thẻ vừa thay đổi'; end if;
 if previous<>p_group_id and not destination_default and 16<=
  (select count(*) from public.cq_tags t where t.owner_id=uid and t.group_id=p_group_id and t.revoked_at is null) then
  raise exception using errcode='23514',message='Nhóm thường chỉ chứa tối đa 16 thẻ';
 end if;
 update public.cq_tags t set name=new_name,group_id=p_group_id
  where t.id=p_tag_id and (t.name is distinct from new_name or t.group_id<>p_group_id);
 if previous<>p_group_id then
  -- The existing move trigger increments the moved tag. Only the remaining peers need a second update.
  update public.cq_tags t set desired_version=t.desired_version+1 from public.cq_groups g
   where t.owner_id=uid and t.revoked_at is null and t.id<>p_tag_id and t.group_id in (previous,p_group_id)
    and g.id=t.group_id and not g.is_default;
 end if;
end $$;
revoke all on function public.cq_edit_tag(uuid,text,uuid) from public,anon,authenticated;
grant execute on function public.cq_edit_tag(uuid,text,uuid) to authenticated;
commit;
