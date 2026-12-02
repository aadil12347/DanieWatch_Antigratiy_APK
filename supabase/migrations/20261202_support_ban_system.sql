-- ============================================================================
-- DanieWatch Support Chat — Admin User Ban / Block System
-- Run this migration once in your Supabase Dashboard → SQL Editor.
-- ============================================================================

-- 1. Dedicated table tracking users blocked from support chat
create table if not exists public.support_banned_users (
  user_id uuid primary key references auth.users(id) on delete cascade,
  banned_by uuid references auth.users(id) on delete set null,
  reason text not null default '',
  banned_at timestamptz not null default now()
);

create index if not exists support_banned_users_banned_at_idx
  on public.support_banned_users (banned_at desc);

alter table public.support_banned_users enable row level security;

-- 2. RLS Policies (uses (select auth.uid()) per Supabase Postgres best practices)
drop policy if exists "Admins manage support_banned_users" on public.support_banned_users;
create policy "Admins manage support_banned_users"
  on public.support_banned_users
  for all
  to authenticated
  using (
    exists (
      select 1 from public.admins a
      where a.user_id = (select auth.uid())
    )
  )
  with check (
    exists (
      select 1 from public.admins a
      where a.user_id = (select auth.uid())
    )
  );

drop policy if exists "Users can read own support ban status" on public.support_banned_users;
create policy "Users can read own support ban status"
  on public.support_banned_users
  for select
  to authenticated
  using (user_id = (select auth.uid()));

-- 3. Server-side enforcement: block banned users from creating tickets or messages
--    (Implemented as BEFORE INSERT triggers so existing RLS policies remain untouched.)
create or replace function public.enforce_support_ban_on_ticket()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if exists (
    select 1 from public.support_banned_users b
    where b.user_id = new.user_id
  ) and not exists (
    select 1 from public.admins a
    where a.user_id = (select auth.uid())
  ) then
    raise exception 'You have been blocked from contacting support.'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_enforce_support_ban_on_ticket on public.support_tickets;
create trigger trg_enforce_support_ban_on_ticket
  before insert on public.support_tickets
  for each row
  execute function public.enforce_support_ban_on_ticket();

create or replace function public.enforce_support_ban_on_message()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if coalesce(new.is_admin, false) = false
     and exists (
       select 1 from public.support_banned_users b
       where b.user_id = new.sender_id
     )
     and not exists (
       select 1 from public.admins a
       where a.user_id = (select auth.uid())
     ) then
    raise exception 'You have been blocked from sending support messages.'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_enforce_support_ban_on_message on public.support_messages;
create trigger trg_enforce_support_ban_on_message
  before insert on public.support_messages
  for each row
  execute function public.enforce_support_ban_on_message();

-- 4. Enable Supabase Realtime on support_banned_users so bans/unbans apply live
do $$
begin
  if not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'support_banned_users'
  ) then
    alter publication supabase_realtime add table public.support_banned_users;
  end if;
end
$$;
