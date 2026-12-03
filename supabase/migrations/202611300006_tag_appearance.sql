begin;

alter table public.cq_tags
 add column icon text check (icon in ('tag','wallet','key','bag')),
 add column color text check (color in ('blue','green','purple','orange'));

-- Reuse ownership checks, group locking and versioning. Both writes roll back together.
create function public.cq_edit_tag_appearance(p_tag_id uuid,p_name text,p_group_id uuid,p_icon text,p_color text)
returns void language plpgsql security definer set search_path='' as $$
begin
 perform public.cq_edit_tag(p_tag_id,p_name,p_group_id);
 update public.cq_tags set icon=p_icon,color=p_color
 where id=p_tag_id and owner_id=auth.uid() and revoked_at is null
 and (icon,color) is distinct from (p_icon,p_color);
end $$;
revoke all on function public.cq_edit_tag_appearance(uuid,text,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.cq_edit_tag_appearance(uuid,text,uuid,text,text) to authenticated;

commit;
