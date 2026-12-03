begin;

alter table public.cq_tags
 add column registered_device_id text unique,
 alter column claim_protocol drop not null,
 add constraint cq_tag_identity_kind check (
  (registered_device_id is null and claim_protocol is not null) or
  (registered_device_id is not null and claim_protocol is null
    and registered_device_id ~ '^CQ-[0-9A-F]{16}$')
 );

-- Dashboard SQL Editor only. An ID identifies the label, not who owns the board.
create function public.cq_register_tag_id(p_owner uuid,p_device_id text) returns uuid
language plpgsql set search_path='' as $$
declare
 code text:=upper(btrim(p_device_id));
 fallback uuid;
 tag uuid;
begin
 if code is null or code !~ '^CQ-[0-9A-F]{16}$' then
  raise exception using errcode='22023',message='Mã thẻ không hợp lệ';
 end if;
 select id into strict fallback from public.cq_groups where owner_id=p_owner and is_default;
 insert into public.cq_tags(owner_id,group_id,name,registered_device_id,claim_protocol)
 values(p_owner,fallback,code,code,null)
 on conflict(registered_device_id) do nothing returning id into tag;
 if tag is null then
  select id into tag from public.cq_tags
   where registered_device_id=code and owner_id=p_owner and revoked_at is null;
  if not found then
   raise exception using errcode='23505',message='Mã đã được đăng ký hoặc đã gỡ';
  end if;
 end if;
 return tag;
end $$;
revoke all on function public.cq_register_tag_id(uuid,text) from public,anon,authenticated,service_role;

create function public.cq_remove_registered_tag(p_tag_id uuid) returns boolean
language plpgsql security definer set search_path='' as $$
begin
 update public.cq_tags set revoked_at=clock_timestamp()
  where id=p_tag_id and owner_id=auth.uid() and registered_device_id is not null and revoked_at is null;
 if found then return true; end if;
 return exists(select from public.cq_tags where id=p_tag_id and owner_id=auth.uid()
  and registered_device_id is not null and revoked_at is not null);
end $$;
revoke all on function public.cq_remove_registered_tag(uuid) from public,anon,authenticated,service_role;
grant execute on function public.cq_remove_registered_tag(uuid) to authenticated;

commit;
