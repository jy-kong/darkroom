-- Darkroom 3.1 cloud sync: Supabase setup
-- Run once: Supabase dashboard → SQL Editor → New query → paste all of this → Run.
-- Safe to run again later: it only adds what is missing.
--
-- What it creates
--   chats     one row per chat (text and settings of each message); deleted chats leave a small marker
--   settings  your Darkroom preferences (never your Pollinations key)
--   shares    snapshots of chats you chose to share by link
--   storage   "darkroom" (private: your images and videos) and "darkroom-share" (public: files in shared chats)
-- Row Level Security limits every row and file to the account that owns it.

-- ---------------------------------------------------------------- tables
create table if not exists public.chats (
  user_id    uuid        not null default auth.uid() references auth.users (id) on delete cascade,
  id         text        not null check (char_length(id) between 1 and 100),
  title      text,
  data       jsonb,
  deleted    boolean     not null default false,
  updated    bigint      not null default 0,            -- device time of the last change (ms)
  server_at  timestamptz not null default clock_timestamp(),
  primary key (user_id, id)
);
create index if not exists chats_user_server_at_idx on public.chats (user_id, server_at);

create table if not exists public.settings (
  user_id    uuid        primary key default auth.uid() references auth.users (id) on delete cascade,
  data       jsonb       not null default '{}'::jsonb,
  updated    bigint      not null default 0,
  server_at  timestamptz not null default clock_timestamp()
);

create table if not exists public.shares (
  id         text        primary key check (char_length(id) between 12 and 64),
  user_id    uuid        not null default auth.uid() references auth.users (id) on delete cascade,
  chat_id    text        not null,
  title      text,
  data       jsonb       not null,
  files      text[]      not null default '{}',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists shares_user_idx on public.shares (user_id);

-- server_at moves forward on every change, so each device can ask "what changed since I last looked?"
create or replace function public.dr_touch() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.server_at := clock_timestamp();
  return new;
end $$;

create or replace function public.dr_touch_share() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;

drop trigger if exists chats_touch on public.chats;
create trigger chats_touch before insert or update on public.chats
  for each row execute function public.dr_touch();
drop trigger if exists settings_touch on public.settings;
create trigger settings_touch before insert or update on public.settings
  for each row execute function public.dr_touch();
drop trigger if exists shares_touch on public.shares;
create trigger shares_touch before update on public.shares
  for each row execute function public.dr_touch_share();

-- ---------------------------------------------------------------- privacy rules
alter table public.chats    enable row level security;
alter table public.settings enable row level security;
alter table public.shares   enable row level security;

drop policy if exists "dr_chats_own" on public.chats;
create policy "dr_chats_own" on public.chats for all to authenticated
  using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);

drop policy if exists "dr_settings_own" on public.settings;
create policy "dr_settings_own" on public.settings for all to authenticated
  using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);

drop policy if exists "dr_shares_own" on public.shares;
create policy "dr_shares_own" on public.shares for all to authenticated
  using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);

-- Supabase no longer exposes new tables to the API automatically, so grant access explicitly.
-- Signed-in users only; the policies above still limit them to their own rows.
grant select, insert, update, delete on table public.chats, public.settings, public.shares to authenticated;
revoke all on table public.chats, public.settings, public.shares from anon;

-- ---------------------------------------------------------------- functions
-- Saves a batch of chats, keeping whichever version of each chat is newest.
create or replace function public.dr_push(rows jsonb)
returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare
  r jsonb;
  n integer;
  applied text[] := '{}';
  skipped text[] := '{}';
begin
  if auth.uid() is null then
    raise exception 'not signed in';
  end if;
  for r in select value from jsonb_array_elements(rows) loop
    insert into public.chats as c (user_id, id, title, data, deleted, updated)
    values (auth.uid(), r->>'id', r->>'title', nullif(r->'data', 'null'::jsonb),
            coalesce((r->>'deleted')::boolean, false), (r->>'updated')::bigint)
    on conflict (user_id, id) do update
      set title = excluded.title, data = excluded.data,
          deleted = excluded.deleted, updated = excluded.updated
      where c.updated < excluded.updated;
    get diagnostics n = row_count;
    if n > 0 then applied := applied || (r->>'id'); else skipped := skipped || (r->>'id'); end if;
  end loop;
  return jsonb_build_object('applied', to_jsonb(applied), 'skipped', to_jsonb(skipped));
end $$;
revoke all on function public.dr_push(jsonb) from public, anon;
grant execute on function public.dr_push(jsonb) to authenticated;

-- Reads one shared chat by its link id. Anyone with the link can call it; nobody can list shares.
create or replace function public.get_share(share_id text)
returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', s.id, 'title', s.title, 'data', s.data,
                            'created_at', s.created_at, 'updated_at', s.updated_at)
  from public.shares s
  where s.id = share_id;
$$;
revoke all on function public.get_share(text) from public;
grant execute on function public.get_share(text) to anon, authenticated;

-- How much of the free plan you are using. Runs with your own rights, so the privacy rules limit it to your rows and files.
create or replace function public.dr_usage()
returns jsonb
language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object(
    'chats',      (select count(*) from public.chats c where c.user_id = auth.uid() and not c.deleted),
    'db_bytes',   (select coalesce(sum(pg_column_size(c.data)), 0) from public.chats c where c.user_id = auth.uid()),
    'files',      (select count(*) from storage.objects o
                    where o.bucket_id in ('darkroom', 'darkroom-share')
                      and (storage.foldername(o.name))[1] = auth.uid()::text),
    'file_bytes', (select coalesce(sum((o.metadata->>'size')::bigint), 0) from storage.objects o
                    where o.bucket_id in ('darkroom', 'darkroom-share')
                      and (storage.foldername(o.name))[1] = auth.uid()::text)
  );
$$;
revoke all on function public.dr_usage() from public, anon;
grant execute on function public.dr_usage() to authenticated;

-- ---------------------------------------------------------------- file storage
-- 50 MB per file is the Free plan's upload limit.
insert into storage.buckets (id, name, public, file_size_limit)
values ('darkroom', 'darkroom', false, 52428800),
       ('darkroom-share', 'darkroom-share', true, 52428800)
on conflict (id) do nothing;

-- Each account can only touch files inside its own folder (named after its user id).
drop policy if exists "dr_files_read" on storage.objects;
create policy "dr_files_read" on storage.objects for select to authenticated
  using (bucket_id in ('darkroom', 'darkroom-share')
         and (storage.foldername(name))[1] = (select auth.uid()::text));

drop policy if exists "dr_files_insert" on storage.objects;
create policy "dr_files_insert" on storage.objects for insert to authenticated
  with check (bucket_id in ('darkroom', 'darkroom-share')
              and (storage.foldername(name))[1] = (select auth.uid()::text));

drop policy if exists "dr_files_update" on storage.objects;
create policy "dr_files_update" on storage.objects for update to authenticated
  using (bucket_id in ('darkroom', 'darkroom-share')
         and (storage.foldername(name))[1] = (select auth.uid()::text))
  with check (bucket_id in ('darkroom', 'darkroom-share')
              and (storage.foldername(name))[1] = (select auth.uid()::text));

drop policy if exists "dr_files_delete" on storage.objects;
create policy "dr_files_delete" on storage.objects for delete to authenticated
  using (bucket_id in ('darkroom', 'darkroom-share')
         and (storage.foldername(name))[1] = (select auth.uid()::text));

-- ---------------------------------------------------------------- live updates
-- Lets an open Darkroom tab hear about changes made on your other devices.
do $$
begin
  alter publication supabase_realtime add table public.chats;
exception
  when duplicate_object then null;
  when undefined_object then null;
end $$;

select 'Darkroom cloud is ready' as status;
