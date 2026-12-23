create table if not exists public.chat_admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  granted_at timestamptz not null default now()
);

create table if not exists public.chat_messages (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  username text not null,
  room text not null check (room in ('general', 'games', 'help')),
  body text not null check (char_length(body) between 1 and 500),
  created_at timestamptz not null default now()
);

create index if not exists chat_messages_room_created_idx
  on public.chat_messages (room, created_at desc);

create table if not exists public.chat_admin_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  username text not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  created_at timestamptz not null default now(),
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz
);

create unique index if not exists chat_admin_requests_one_pending_idx
  on public.chat_admin_requests (user_id) where status = 'pending';

create or replace function public.is_chat_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.chat_admins
    where user_id = auth.uid()
  );
$$;

revoke all on function public.is_chat_admin() from public, anon, authenticated;
grant execute on function public.is_chat_admin() to authenticated;

create or replace function public.prepare_chat_message()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or new.user_id is distinct from auth.uid() then
    raise exception 'Messages must be sent by the signed-in user';
  end if;

  select coalesce(
      nullif(u.raw_user_meta_data ->> 'username', ''),
      nullif(u.raw_user_meta_data ->> 'user_name', ''),
      nullif(u.raw_user_meta_data ->> 'preferred_username', ''),
      nullif(u.raw_user_meta_data ->> 'full_name', ''),
      nullif(u.raw_user_meta_data ->> 'name', ''),
      split_part(u.email, '@', 1),
      'Player'
    )
    into new.username
    from auth.users as u
    where u.id = auth.uid();

  new.body := regexp_replace(
    btrim(new.body),
    '\m(fuck(er|ing|ed|s)?|shit(ty|ting|s)?|bitch(es)?|asshole|bastard|damn|dick|piss(ed|ing)?|crap)\M',
    '****',
    'gi'
  );
  new.created_at := now();

  if char_length(new.body) < 1 or char_length(new.body) > 500 then
    raise exception 'Messages must contain between 1 and 500 characters';
  end if;
  if new.room not in ('general', 'games', 'help') then
    raise exception 'Unknown chat room';
  end if;

  return new;
end;
$$;

create or replace function public.prepare_chat_admin_request()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or new.user_id is distinct from auth.uid() then
    raise exception 'Admin requests must belong to the signed-in user';
  end if;

  select coalesce(
      nullif(u.raw_user_meta_data ->> 'username', ''),
      nullif(u.raw_user_meta_data ->> 'user_name', ''),
      nullif(u.raw_user_meta_data ->> 'preferred_username', ''),
      nullif(u.raw_user_meta_data ->> 'full_name', ''),
      nullif(u.raw_user_meta_data ->> 'name', ''),
      split_part(u.email, '@', 1),
      'Player'
    )
    into new.username
    from auth.users as u
    where u.id = auth.uid();

  new.status := 'pending';
  new.created_at := now();
  new.reviewed_by := null;
  new.reviewed_at := null;
  return new;
end;
$$;

drop trigger if exists chat_messages_prepare on public.chat_messages;
create trigger chat_messages_prepare
  before insert on public.chat_messages
  for each row execute function public.prepare_chat_message();

drop trigger if exists chat_admin_requests_prepare on public.chat_admin_requests;
create trigger chat_admin_requests_prepare
  before insert on public.chat_admin_requests
  for each row execute function public.prepare_chat_admin_request();

revoke all on function public.prepare_chat_message() from public, anon, authenticated;
revoke all on function public.prepare_chat_admin_request() from public, anon, authenticated;

create or replace function public.review_chat_admin_request(p_request_id uuid, p_approve boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user_id uuid;
  current_status text;
begin
  if not public.is_chat_admin() then
    raise exception 'Only chat admins can review admin requests';
  end if;

  select user_id, status
    into target_user_id, current_status
    from public.chat_admin_requests
    where id = p_request_id
    for update;

  if target_user_id is null or current_status <> 'pending' then
    raise exception 'This admin request is no longer pending';
  end if;

  if p_approve then
    insert into public.chat_admins (user_id)
      values (target_user_id)
      on conflict (user_id) do nothing;
  end if;

  update public.chat_admin_requests
    set status = case when p_approve then 'approved' else 'rejected' end,
        reviewed_by = auth.uid(),
        reviewed_at = now()
    where id = p_request_id;
end;
$$;

revoke all on function public.review_chat_admin_request(uuid, boolean) from public, anon, authenticated;
grant execute on function public.review_chat_admin_request(uuid, boolean) to authenticated;

alter table public.chat_admins enable row level security;
alter table public.chat_messages enable row level security;
alter table public.chat_admin_requests enable row level security;

drop policy if exists "chat admins can read own admin status" on public.chat_admins;
create policy "chat admins can read own admin status"
  on public.chat_admins for select to authenticated
  using (user_id = auth.uid() or public.is_chat_admin());

drop policy if exists "signed-in users can read chat" on public.chat_messages;
create policy "signed-in users can read chat"
  on public.chat_messages for select to authenticated
  using (auth.uid() is not null);

drop policy if exists "users can send their own chat messages" on public.chat_messages;
create policy "users can send their own chat messages"
  on public.chat_messages for insert to authenticated
  with check (user_id = auth.uid());

drop policy if exists "admins can delete chat messages" on public.chat_messages;
create policy "admins can delete chat messages"
  on public.chat_messages for delete to authenticated
  using (public.is_chat_admin());

drop policy if exists "users can view own requests and admins can view all" on public.chat_admin_requests;
create policy "users can view own requests and admins can view all"
  on public.chat_admin_requests for select to authenticated
  using (user_id = auth.uid() or public.is_chat_admin());

drop policy if exists "users can request admin access" on public.chat_admin_requests;
create policy "users can request admin access"
  on public.chat_admin_requests for insert to authenticated
  with check (
    user_id = auth.uid()
    and status = 'pending'
    and reviewed_by is null
    and reviewed_at is null
  );

revoke all on public.chat_admins, public.chat_messages, public.chat_admin_requests from anon, authenticated;
grant select on public.chat_admins to authenticated;
grant select, insert, delete on public.chat_messages to authenticated;
grant select, insert on public.chat_admin_requests to authenticated;

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'chat_messages'
  ) then
    alter publication supabase_realtime add table public.chat_messages;
  end if;
end;
$$;

create table if not exists public.browser_search_limits (
  client_hash text primary key check (client_hash ~ '^[a-f0-9]{64}$'),
  window_started_at timestamptz not null,
  request_count integer not null check (request_count > 0)
);

alter table public.browser_search_limits enable row level security;
revoke all on public.browser_search_limits from public, anon, authenticated;

create or replace function public.consume_browser_search_quota(p_client_hash text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_window timestamptz := date_trunc('minute', now());
  current_count integer;
begin
  if p_client_hash !~ '^[a-f0-9]{64}$' then
    raise exception 'Invalid search client key';
  end if;

  insert into public.browser_search_limits (client_hash, window_started_at, request_count)
    values (p_client_hash, current_window, 1)
  on conflict (client_hash) do update
    set window_started_at = case
          when public.browser_search_limits.window_started_at < current_window then current_window
          else public.browser_search_limits.window_started_at
        end,
        request_count = case
          when public.browser_search_limits.window_started_at < current_window then 1
          else public.browser_search_limits.request_count + 1
        end
  returning request_count into current_count;

  return current_count <= 10;
end;
$$;

revoke all on function public.consume_browser_search_quota(text) from public, anon, authenticated;
grant execute on function public.consume_browser_search_quota(text) to service_role;
