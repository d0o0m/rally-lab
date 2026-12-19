-- =====================================================================
-- Rally Lab: JCVC season database (Supabase)
-- =====================================================================
-- Run this whole file once in the Supabase dashboard: SQL Editor → New
-- query → paste → Run. It is safe to run again; it won't duplicate data
-- or delete anything.
--
-- No secrets in this file. It is committed to the public repo on purpose.
--
-- Who can do what:
--   * Anyone with the app (signed out) can READ the season: the roster,
--     every match and the season stats. Nothing else.
--   * Scorekeepers sign in with name + 4-digit PIN (Supabase anonymous
--     sign-in, no email or phone number). Only signed-in scorekeepers can
--     send matches to the season.
--   * A scorekeeper can change only the matches they recorded, unless they
--     take over a live match (for example when the first phone dies).
--   * Only the organizer can add / remove / rename scorekeepers, reset
--     PINs, edit the roster, start a new season and delete matches.
--   * PINs are stored only as bcrypt hashes. 5 wrong PINs lock a name for
--     15 minutes.
--   * All changes go through the functions below; the app cannot write to
--     the tables directly.
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------

create table if not exists public.seasons (
  id          uuid primary key default gen_random_uuid(),
  name        text not null unique check (char_length(btrim(name)) between 1 and 20),
  starts_on   date not null,
  ends_on     date not null,
  is_current  boolean not null default false,
  created_at  timestamptz not null default now(),
  check (ends_on >= starts_on)
);
create unique index if not exists seasons_one_current on public.seasons (is_current) where is_current;

create table if not exists public.players (
  id          uuid primary key default gen_random_uuid(),
  season_id   uuid not null references public.seasons(id) on delete cascade,
  number      text not null check (number ~ '^[0-9]{1,2}$'),
  name        text not null check (char_length(btrim(name)) between 1 and 30),
  active      boolean not null default true,   -- removed players keep their stats
  created_at  timestamptz not null default now()
);
create unique index if not exists players_season_number_uq
  on public.players (season_id, number) where active;

create table if not exists public.scorers (
  id               uuid primary key default gen_random_uuid(),
  display_name     text not null check (char_length(btrim(display_name)) between 1 and 30),
  pin_hash         text,                       -- null until they pick a PIN
  is_organizer     boolean not null default false,
  active           boolean not null default true,
  failed_attempts  integer not null default 0,
  locked_until     timestamptz,
  created_at       timestamptz not null default now()
);
create unique index if not exists scorers_name_uq on public.scorers (lower(btrim(display_name)));

-- Which signed-in phone session belongs to which scorekeeper.
create table if not exists public.scorer_devices (
  user_id     uuid primary key references auth.users(id) on delete cascade,
  scorer_id   uuid not null references public.scorers(id) on delete cascade,
  created_at  timestamptz not null default now()
);

-- One row per match. "data" holds the whole match as the app records it:
-- every point, stat, lineup and set. The phone sends the latest copy;
-- "version" only goes up, so an old copy arriving late never overwrites
-- a newer one.
create table if not exists public.matches (
  id                 uuid primary key,          -- made by the phone, so offline retries don't duplicate
  season_id          uuid not null references public.seasons(id) on delete cascade,
  scorer_id          uuid not null references public.scorers(id),
  scorer_name        text not null,
  opponent           text not null check (char_length(btrim(opponent)) between 1 and 60),
  event_name         text check (event_name is null or char_length(event_name) <= 60),
  match_date         date not null,
  counts_for_season  boolean not null default true,
  status             text not null default 'live' check (status in ('live', 'final')),
  sets_us            smallint not null default 0 check (sets_us between 0 and 3),
  sets_them          smallint not null default 0 check (sets_them between 0 and 3),
  data               jsonb not null check (jsonb_typeof(data) = 'object' and octet_length(data::text) <= 2000000),
  version            integer not null check (version > 0),
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
create index if not exists matches_season_date_idx on public.matches (season_id, match_date);

-- ---------------------------------------------------------------------
-- Helper functions
-- ---------------------------------------------------------------------

create or replace function public.my_scorer_id() returns uuid
language sql stable security definer set search_path = public as $$
  select s.id from public.scorer_devices d
  join public.scorers s on s.id = d.scorer_id
  where d.user_id = auth.uid() and s.active
$$;

create or replace function public.i_am_organizer() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((
    select s.is_organizer from public.scorer_devices d
    join public.scorers s on s.id = d.scorer_id
    where d.user_id = auth.uid() and s.active), false)
$$;

create or replace function public.current_season_id() returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.seasons where is_current
$$;

-- ---------------------------------------------------------------------
-- Row-level security: reading is open, writing only through functions
-- ---------------------------------------------------------------------

alter table public.seasons        enable row level security;
alter table public.players        enable row level security;
alter table public.scorers        enable row level security;
alter table public.scorer_devices enable row level security;
alter table public.matches        enable row level security;

revoke all on public.seasons, public.players, public.scorers,
              public.scorer_devices, public.matches from anon, authenticated;
grant select on public.seasons, public.players, public.matches to anon, authenticated;
-- scorers and scorer_devices: no direct access at all (names come from list_scorers()).

drop policy if exists seasons_read on public.seasons;
create policy seasons_read on public.seasons for select to anon, authenticated using (true);

drop policy if exists players_read on public.players;
create policy players_read on public.players for select to anon, authenticated using (true);

drop policy if exists matches_read on public.matches;
create policy matches_read on public.matches for select to anon, authenticated using (true);

-- ---------------------------------------------------------------------
-- Sign-in functions
-- ---------------------------------------------------------------------

-- Names for the "tap your name" list, visible before sign-in.
create or replace function public.list_scorers()
returns table (id uuid, display_name text, has_pin boolean, is_organizer boolean)
language sql stable security definer set search_path = public as $$
  select s.id, s.display_name, s.pin_hash is not null, s.is_organizer
  from public.scorers s
  where s.active
  order by lower(s.display_name)
$$;

create or replace function public._link_device(p_scorer uuid) returns void
language sql security definer set search_path = public as $$
  insert into public.scorer_devices (user_id, scorer_id) values (auth.uid(), p_scorer)
  on conflict (user_id) do update set scorer_id = excluded.scorer_id, created_at = now()
$$;

-- First time (or after a reset): choose a PIN. Fails if the name already has one.
create or replace function public.scorer_set_pin(p_scorer uuid, p_pin text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare s public.scorers;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'no_session'); end if;
  if p_pin is null or p_pin !~ '^[0-9]{4}$' then
    return jsonb_build_object('ok', false, 'error', 'pin_format');
  end if;
  select * into s from public.scorers where id = p_scorer and active for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'unknown_scorer'); end if;
  if s.pin_hash is not null then return jsonb_build_object('ok', false, 'error', 'already_has_pin'); end if;
  update public.scorers
     set pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf')),
         failed_attempts = 0, locked_until = null
   where id = p_scorer;
  perform public._link_device(p_scorer);
  return jsonb_build_object('ok', true, 'scorer_id', s.id, 'display_name', s.display_name,
                            'is_organizer', s.is_organizer);
end $$;

-- Sign in with name + PIN. 5 wrong tries lock the name for 15 minutes.
create or replace function public.scorer_sign_in(p_scorer uuid, p_pin text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare s public.scorers;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'no_session'); end if;
  select * into s from public.scorers where id = p_scorer and active for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'unknown_scorer'); end if;
  if s.pin_hash is null then return jsonb_build_object('ok', false, 'error', 'needs_pin'); end if;
  if s.locked_until is not null and s.locked_until > now() then
    return jsonb_build_object('ok', false, 'error', 'locked', 'locked_until', s.locked_until);
  end if;
  if p_pin is null or p_pin !~ '^[0-9]{4}$'
     or extensions.crypt(p_pin, s.pin_hash) <> s.pin_hash then
    if s.failed_attempts + 1 >= 5 then
      update public.scorers set failed_attempts = 0,
             locked_until = now() + interval '15 minutes' where id = p_scorer;
      return jsonb_build_object('ok', false, 'error', 'locked',
                                'locked_until', now() + interval '15 minutes');
    end if;
    update public.scorers set failed_attempts = s.failed_attempts + 1 where id = p_scorer;
    return jsonb_build_object('ok', false, 'error', 'wrong_pin',
                              'attempts_left', 5 - (s.failed_attempts + 1));
  end if;
  update public.scorers set failed_attempts = 0, locked_until = null where id = p_scorer;
  perform public._link_device(p_scorer);
  return jsonb_build_object('ok', true, 'scorer_id', s.id, 'display_name', s.display_name,
                            'is_organizer', s.is_organizer);
end $$;

-- Who am I on this phone? Null if not signed in as a scorekeeper.
create or replace function public.my_scorer() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('scorer_id', s.id, 'display_name', s.display_name,
                            'is_organizer', s.is_organizer)
  from public.scorer_devices d join public.scorers s on s.id = d.scorer_id
  where d.user_id = auth.uid() and s.active
$$;

create or replace function public.scorer_sign_out() returns void
language sql security definer set search_path = public as $$
  delete from public.scorer_devices where user_id = auth.uid()
$$;

-- ---------------------------------------------------------------------
-- Organizer: scorekeepers
-- ---------------------------------------------------------------------

create or replace function public.admin_add_scorer(p_name text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare new_id uuid;
begin
  if not public.i_am_organizer() then return jsonb_build_object('ok', false, 'error', 'not_organizer'); end if;
  if p_name is null or char_length(btrim(p_name)) not between 1 and 30 then
    return jsonb_build_object('ok', false, 'error', 'name_format');
  end if;
  -- A removed scorekeeper with the same name comes back (their matches were kept).
  update public.scorers set active = true, pin_hash = null, failed_attempts = 0, locked_until = null
   where lower(btrim(display_name)) = lower(btrim(p_name)) and not active
  returning id into new_id;
  if new_id is null then
    begin
      insert into public.scorers (display_name) values (btrim(p_name)) returning id into new_id;
    exception when unique_violation then
      return jsonb_build_object('ok', false, 'error', 'name_taken');
    end;
  end if;
  return jsonb_build_object('ok', true, 'scorer_id', new_id);
end $$;

create or replace function public.admin_rename_scorer(p_scorer uuid, p_name text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.i_am_organizer() then return jsonb_build_object('ok', false, 'error', 'not_organizer'); end if;
  if p_name is null or char_length(btrim(p_name)) not between 1 and 30 then
    return jsonb_build_object('ok', false, 'error', 'name_format');
  end if;
  begin
    update public.scorers set display_name = btrim(p_name) where id = p_scorer;
  exception when unique_violation then
    return jsonb_build_object('ok', false, 'error', 'name_taken');
  end;
  if not found then return jsonb_build_object('ok', false, 'error', 'unknown_scorer'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- "Remove" keeps their matches but stops them signing in.
create or replace function public.admin_remove_scorer(p_scorer uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.i_am_organizer() then return jsonb_build_object('ok', false, 'error', 'not_organizer'); end if;
  if p_scorer = public.my_scorer_id() then return jsonb_build_object('ok', false, 'error', 'cannot_remove_self'); end if;
  update public.scorers set active = false where id = p_scorer;
  if not found then return jsonb_build_object('ok', false, 'error', 'unknown_scorer'); end if;
  delete from public.scorer_devices where scorer_id = p_scorer;
  return jsonb_build_object('ok', true);
end $$;

-- Forgotten PIN: clear it and sign that person out everywhere.
create or replace function public.admin_reset_pin(p_scorer uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.i_am_organizer() then return jsonb_build_object('ok', false, 'error', 'not_organizer'); end if;
  update public.scorers set pin_hash = null, failed_attempts = 0, locked_until = null where id = p_scorer;
  if not found then return jsonb_build_object('ok', false, 'error', 'unknown_scorer'); end if;
  delete from public.scorer_devices where scorer_id = p_scorer;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------
-- Organizer: roster and seasons
-- ---------------------------------------------------------------------

-- Add a player to the current season (p_player null) or edit one.
create or replace function public.admin_save_player(p_player uuid, p_number text, p_name text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare pid uuid; season uuid := public.current_season_id();
begin
  if not public.i_am_organizer() then return jsonb_build_object('ok', false, 'error', 'not_organizer'); end if;
  if p_number is null or btrim(p_number) !~ '^[0-9]{1,2}$' then
    return jsonb_build_object('ok', false, 'error', 'number_format');
  end if;
  if p_name is null or char_length(btrim(p_name)) not between 1 and 30 then
    return jsonb_build_object('ok', false, 'error', 'name_format');
  end if;
  begin
    if p_player is null then
      if season is null then return jsonb_build_object('ok', false, 'error', 'no_season'); end if;
      insert into public.players (season_id, number, name)
      values (season, btrim(p_number), btrim(p_name)) returning id into pid;
    else
      update public.players set number = btrim(p_number), name = btrim(p_name)
       where id = p_player and active returning id into pid;
      if pid is null then return jsonb_build_object('ok', false, 'error', 'unknown_player'); end if;
    end if;
  exception when unique_violation then
    return jsonb_build_object('ok', false, 'error', 'number_taken');
  end;
  return jsonb_build_object('ok', true, 'player_id', pid);
end $$;

-- Removing a player keeps their stats in past matches.
create or replace function public.admin_remove_player(p_player uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.i_am_organizer() then return jsonb_build_object('ok', false, 'error', 'not_organizer'); end if;
  update public.players set active = false where id = p_player and active;
  if not found then return jsonb_build_object('ok', false, 'error', 'unknown_player'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- Start a new season and make it current. Optionally copies the current roster.
create or replace function public.admin_start_season(p_name text, p_starts date, p_ends date, p_copy_roster boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare old_id uuid := public.current_season_id(); new_id uuid;
begin
  if not public.i_am_organizer() then return jsonb_build_object('ok', false, 'error', 'not_organizer'); end if;
  if p_name is null or char_length(btrim(p_name)) not between 1 and 20 then
    return jsonb_build_object('ok', false, 'error', 'name_format');
  end if;
  if p_starts is null or p_ends is null or p_ends < p_starts then
    return jsonb_build_object('ok', false, 'error', 'date_format');
  end if;
  update public.seasons set is_current = false where is_current;
  begin
    insert into public.seasons (name, starts_on, ends_on, is_current)
    values (btrim(p_name), p_starts, p_ends, true) returning id into new_id;
  exception when unique_violation then
    update public.seasons set is_current = true where id = old_id;
    return jsonb_build_object('ok', false, 'error', 'name_taken');
  end;
  if coalesce(p_copy_roster, false) and old_id is not null then
    insert into public.players (season_id, number, name)
    select new_id, number, name from public.players where season_id = old_id and active;
  end if;
  return jsonb_build_object('ok', true, 'season_id', new_id);
end $$;

-- ---------------------------------------------------------------------
-- Matches
-- ---------------------------------------------------------------------

-- The phone calls this after every change (and again from its upload queue
-- when signal returns). p holds: id, season_id, opponent, event_name,
-- match_date, counts_for_season, status, sets_us, sets_them, version, data.
create or replace function public.save_match(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  me uuid := public.my_scorer_id();
  me_name text;
  m public.matches;
  had_row boolean;
  v_id uuid; v_season uuid; v_version int;
begin
  if me is null then return jsonb_build_object('ok', false, 'error', 'not_signed_in'); end if;
  begin
    v_id := (p->>'id')::uuid;
    v_season := (p->>'season_id')::uuid;
    v_version := (p->>'version')::int;
  exception when others then
    return jsonb_build_object('ok', false, 'error', 'bad_match');
  end;
  if v_id is null or v_season is null or v_version is null or v_version < 1
     or jsonb_typeof(p->'data') is distinct from 'object' then
    return jsonb_build_object('ok', false, 'error', 'bad_match');
  end if;
  if not exists (select 1 from public.seasons where id = v_season) then
    return jsonb_build_object('ok', false, 'error', 'unknown_season');
  end if;
  select display_name into me_name from public.scorers where id = me;

  select * into m from public.matches where id = v_id for update;
  had_row := found;
  if had_row then
    if m.scorer_id <> me and not public.i_am_organizer() then
      return jsonb_build_object('ok', false, 'error', 'not_your_match', 'scorer_name', m.scorer_name);
    end if;
    if v_version <= m.version then
      -- Already have this copy or a newer one: nothing to do.
      return jsonb_build_object('ok', true, 'version', m.version, 'stale', v_version < m.version);
    end if;
  end if;

  begin
    if had_row then
      update public.matches set
        season_id = v_season,
        opponent = btrim(p->>'opponent'),
        event_name = nullif(btrim(coalesce(p->>'event_name', '')), ''),
        match_date = (p->>'match_date')::date,
        counts_for_season = coalesce((p->>'counts_for_season')::boolean, true),
        status = coalesce(p->>'status', 'live'),
        sets_us = coalesce((p->>'sets_us')::smallint, 0),
        sets_them = coalesce((p->>'sets_them')::smallint, 0),
        data = p->'data',
        version = v_version,
        updated_at = now()
      where id = v_id;
    else
      insert into public.matches (id, season_id, scorer_id, scorer_name, opponent, event_name,
        match_date, counts_for_season, status, sets_us, sets_them, data, version)
      values (v_id, v_season, me, me_name, btrim(p->>'opponent'),
        nullif(btrim(coalesce(p->>'event_name', '')), ''),
        (p->>'match_date')::date,
        coalesce((p->>'counts_for_season')::boolean, true),
        coalesce(p->>'status', 'live'),
        coalesce((p->>'sets_us')::smallint, 0),
        coalesce((p->>'sets_them')::smallint, 0),
        p->'data', v_version);
    end if;
  exception when others then
    -- check constraints (opponent missing, bad status, too big ...) or bad values
    return jsonb_build_object('ok', false, 'error', 'bad_match', 'detail', sqlerrm);
  end;
  return jsonb_build_object('ok', true, 'version', v_version, 'stale', false);
end $$;

-- The scorekeeper's phone died: another scorekeeper takes over a live match.
-- The organizer can take over any match.
create or replace function public.take_over_match(p_match uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := public.my_scorer_id(); m public.matches;
begin
  if me is null then return jsonb_build_object('ok', false, 'error', 'not_signed_in'); end if;
  select * into m from public.matches where id = p_match for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'unknown_match'); end if;
  if m.status <> 'live' and not public.i_am_organizer() then
    return jsonb_build_object('ok', false, 'error', 'match_final');
  end if;
  update public.matches
     set scorer_id = me, scorer_name = (select display_name from public.scorers where id = me)
   where id = p_match;
  return jsonb_build_object('ok', true, 'version', m.version);
end $$;

create or replace function public.admin_delete_match(p_match uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.i_am_organizer() then return jsonb_build_object('ok', false, 'error', 'not_organizer'); end if;
  delete from public.matches where id = p_match;
  if not found then return jsonb_build_object('ok', false, 'error', 'unknown_match'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------
-- Function permissions
-- ---------------------------------------------------------------------

revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function public.list_scorers(), public.current_season_id() to anon, authenticated;
grant execute on function
  public.my_scorer_id(), public.i_am_organizer(),
  public.scorer_set_pin(uuid, text), public.scorer_sign_in(uuid, text),
  public.my_scorer(), public.scorer_sign_out(),
  public.admin_add_scorer(text), public.admin_rename_scorer(uuid, text),
  public.admin_remove_scorer(uuid), public.admin_reset_pin(uuid),
  public.admin_save_player(uuid, text, text), public.admin_remove_player(uuid),
  public.admin_start_season(text, date, date, boolean),
  public.save_match(jsonb), public.take_over_match(uuid), public.admin_delete_match(uuid)
  to authenticated;

-- ---------------------------------------------------------------------
-- Starting data: the 2027 season and the organizer. The organizer picks a
-- PIN in the app the first time (tap your name), and can rename
-- 'Organizer' to their own name there.
-- ---------------------------------------------------------------------

insert into public.seasons (name, starts_on, ends_on, is_current)
select '2027', date '2027-01-01', date '2027-12-31', true
where not exists (select 1 from public.seasons);

insert into public.scorers (display_name, is_organizer)
select 'Organizer', true
where not exists (select 1 from public.scorers where is_organizer);
