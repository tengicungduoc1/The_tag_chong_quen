-- Apply once using a privileged migration role in a Supabase database, never a client.
begin;
create table public.cq_groups (
 id uuid primary key default gen_random_uuid(), owner_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
 name text not null check (name=btrim(name) and length(name) between 1 and 64), enabled boolean not null default false,
 is_default boolean not null default false, check(not is_default or not enabled), unique(owner_id,id)
);
create unique index cq_single_default on public.cq_groups(owner_id) where is_default;
create table public.cq_tags (
 id uuid primary key default gen_random_uuid(), owner_id uuid not null references auth.users(id) on delete cascade,
 name text not null check(length(btrim(name)) between 1 and 64), group_id uuid not null,
 foreign key(owner_id,group_id) references public.cq_groups(owner_id,id) deferrable initially deferred,
 unique(owner_id,id)
);
create index cq_tags_by_group on public.cq_tags(owner_id,group_id);
create table public.cq_observations (
 owner_id uuid not null, tag_id uuid not null, observer_id uuid not null, observed_at timestamptz not null,
 state text not null check(state in ('seen','missing')), report_id uuid not null,
 primary key(owner_id,observer_id,report_id), check(tag_id<>observer_id),
 foreign key(owner_id,tag_id) references public.cq_tags(owner_id,id) on delete cascade,
 foreign key(owner_id,observer_id) references public.cq_tags(owner_id,id) on delete cascade
);
create index cq_obs_recent on public.cq_observations(owner_id,observed_at desc,tag_id,observer_id);
create function public.cq_init_default() returns trigger language plpgsql security definer set search_path='' as $$
begin
 insert into public.cq_groups(owner_id,name,is_default) values(new.id,'Chưa phân nhóm',true);
 return new;
end $$;
revoke all on function public.cq_init_default() from public, anon, authenticated;
create trigger cq_new_account after insert on auth.users for each row execute function public.cq_init_default();
insert into public.cq_groups(owner_id,name,is_default) select id,'Chưa phân nhóm',true from auth.users on conflict do nothing;

alter table public.cq_groups enable row level security;
alter table public.cq_tags enable row level security;
alter table public.cq_observations enable row level security;
revoke all on public.cq_groups,public.cq_tags,public.cq_observations from public,anon,authenticated;
grant select on public.cq_groups,public.cq_tags,public.cq_observations to authenticated;
grant insert(name,enabled),update(name,enabled) on public.cq_groups to authenticated;
create policy cq_group_read on public.cq_groups for select to authenticated using(owner_id=(select auth.uid()));
create policy cq_group_create on public.cq_groups for insert to authenticated with check(owner_id=(select auth.uid()) and not is_default);
create policy cq_group_change on public.cq_groups for update to authenticated using(owner_id=(select auth.uid()) and not is_default) with check(owner_id=(select auth.uid()) and not is_default);
create policy cq_tag_read on public.cq_tags for select to authenticated using(owner_id=(select auth.uid()));
create policy cq_report_read on public.cq_observations for select to authenticated using(owner_id=(select auth.uid()));
-- No client registration/evidence write. Physical pairing and signed report verification are separate prerequisites.
create function public.cq_delete_group(p_group_id uuid) returns void language plpgsql security definer set search_path='' as $$
declare uid uuid := auth.uid(); fallback uuid;
begin
 perform 1 from public.cq_groups where id=p_group_id and owner_id=uid and not is_default for update;
 if not found then raise exception using errcode='42501', message='Không được xóa nhóm này'; end if;
 select id into strict fallback from public.cq_groups where owner_id=uid and is_default;
 update public.cq_tags set group_id=fallback where owner_id=uid and group_id=p_group_id;
 delete from public.cq_groups where id=p_group_id and owner_id=uid and not is_default;
end $$;
revoke all on function public.cq_delete_group(uuid) from public,anon,authenticated;
grant execute on function public.cq_delete_group(uuid) to authenticated;
commit;
