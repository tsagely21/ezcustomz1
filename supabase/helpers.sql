-- Helpers: helper.html login (username + password, not Supabase Auth), days a helper can come, and help requests from the admin panel.
-- Flow: helper marks available days -> admin taps a day "ask a helper" (help_requests, open) -> a helper accepts (confirmed) -> helper.html shows that day's jobs.
-- Run once in Supabase SQL Editor, after help_days.sql. Safe to run again. Needs pgcrypto (in schema extensions).
-- Logins are created from the admin panel (admin_set_helper); never put a password in this file.

create table if not exists public.helpers (
  id uuid primary key default gen_random_uuid(),
  username text not null unique check (username = lower(username) and length(username) between 2 and 40),
  pass_hash text not null,
  name text not null default '' check (length(name) <= 60),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create table if not exists public.helper_sessions (
  token_hash text primary key,
  helper_id uuid not null references public.helpers(id) on delete cascade,
  expires_at timestamptz not null default now() + interval '30 days'
);
create table if not exists public.helper_login_tries (username text not null, at timestamptz not null default now());
create index if not exists helper_login_tries_idx on public.helper_login_tries (username, at);
create table if not exists public.helper_availability (
  helper_id uuid not null references public.helpers(id) on delete cascade,
  day date not null,
  primary key (helper_id, day)
);
create table if not exists public.help_requests (
  id uuid primary key default gen_random_uuid(),
  day date not null,
  note text not null default '' check (length(note) <= 300),
  status text not null default 'open' check (status in ('open', 'confirmed', 'cancelled')),
  helper_id uuid references public.helpers(id) on delete set null,
  created_at timestamptz not null default now(),
  answered_at timestamptz
);
create unique index if not exists help_requests_one_live_per_day on public.help_requests (day) where status <> 'cancelled';
do $$ declare t text; begin
  foreach t in array array['helpers','helper_sessions','helper_login_tries','helper_availability','help_requests'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
  end loop;
end $$;

-- Token -> helper id, or raise bad_session.
create or replace function public.helper_from_token(p_token text)
returns uuid language plpgsql stable security definer set search_path = public, extensions as $$
declare v uuid;
begin
  select s.helper_id into v from public.helper_sessions s join public.helpers h on h.id = s.helper_id
   where s.token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex') and s.expires_at > now() and h.active;
  if v is null then raise exception 'bad_session'; end if;
  return v;
end $$;
revoke execute on function public.helper_from_token(text) from public, anon, authenticated;

-- Login: returns a session token (only its hash is stored). 8 wrong tries per username in 15 min locks it for a while.
create or replace function public.helper_login(p_username text, p_password text)
returns json language plpgsql volatile security definer set search_path = public, extensions as $$
declare u text := lower(trim(coalesce(p_username, ''))); h public.helpers; tok text;
begin
  delete from public.helper_login_tries where at < now() - interval '1 day';
  if (select count(*) from public.helper_login_tries where username = u and at > now() - interval '15 minutes') >= 8 then
    raise exception 'too_many_tries'; end if;
  select * into h from public.helpers where username = u and active;
  if h.id is null or h.pass_hash <> crypt(coalesce(p_password, ''), h.pass_hash) then
    insert into public.helper_login_tries (username) values (u);
    raise exception 'bad_login'; end if;
  delete from public.helper_sessions where helper_id = h.id and expires_at < now();
  tok := encode(gen_random_bytes(32), 'hex');
  insert into public.helper_sessions (token_hash, helper_id) values (encode(digest(tok, 'sha256'), 'hex'), h.id);
  return json_build_object('token', tok, 'name', coalesce(nullif(h.name, ''), h.username));
end $$;
grant execute on function public.helper_login(text, text) to anon, authenticated;

create or replace function public.helper_logout(p_token text)
returns void language sql volatile security definer set search_path = public, extensions as $$
  delete from public.helper_sessions where token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex');
$$;
grant execute on function public.helper_logout(text) to anon, authenticated;

-- Everything helper.html shows: my available days, open requests, my confirmed days with their jobs
-- (first name, vehicle, service, drop-off time, quote lines without contact info or prices).
create or replace function public.helper_get(p_token text)
returns json language plpgsql stable security definer set search_path = public, extensions as $$
declare me uuid := public.helper_from_token(p_token);
begin
  return json_build_object(
    'name', (select coalesce(nullif(name, ''), username) from public.helpers where id = me),
    'available', coalesce((select json_agg(day order by day) from public.helper_availability where helper_id = me and day >= current_date), '[]'),
    'requests', coalesce((select json_agg(json_build_object('id', r.id, 'day', r.day, 'note', r.note, 'status', r.status, 'mine', r.helper_id = me,
        'jobs', case when r.helper_id = me then coalesce((select json_agg(json_build_object(
            'first', split_part(trim(b.name), ' ', 1), 'service', b.service, 'dropoff', b.dropoff_time,
            'details', (select string_agg(regexp_replace(l, '\s*\(\+?\$[^)]*\)', '', 'g'), E'\n') from unnest(string_to_array(coalesce(b.selections, ''), E'\n')) l
              where l <> '' and l !~* '^(quote request|project|estimate|deposit|preferred date|squeeze-in|name|phone|email)\y')
          ) order by b.slot, b.created_at) from public.bookings b where b.slot_date = r.day and b.status = 'approved'), '[]') else '[]' end
      ) order by r.day) from public.help_requests r
      where r.day >= current_date and (r.status = 'open' or (r.status = 'confirmed' and r.helper_id = me))), '[]'));
end $$;
grant execute on function public.helper_get(text) to anon, authenticated;

create or replace function public.helper_set_available(p_token text, p_day date, p_on boolean)
returns void language plpgsql volatile security definer set search_path = public, extensions as $$
declare me uuid := public.helper_from_token(p_token);
begin
  if p_day < current_date or p_day > current_date + 400 then raise exception 'bad_day'; end if;
  if p_on then insert into public.helper_availability values (me, p_day) on conflict do nothing;
  else delete from public.helper_availability where helper_id = me and day = p_day; end if;
end $$;
grant execute on function public.helper_set_available(text, date, boolean) to anon, authenticated;

-- Accept an open request (first helper wins) or drop one you accepted (it reopens).
create or replace function public.helper_answer(p_token text, p_id uuid, p_accept boolean)
returns void language plpgsql volatile security definer set search_path = public, extensions as $$
declare me uuid := public.helper_from_token(p_token);
begin
  if p_accept then
    update public.help_requests set status = 'confirmed', helper_id = me, answered_at = now() where id = p_id and status = 'open' and day >= current_date;
    if not found then raise exception 'request_gone'; end if;
    insert into public.helper_availability values (me, (select day from public.help_requests where id = p_id)) on conflict do nothing;
  else
    update public.help_requests set status = 'open', helper_id = null, answered_at = now() where id = p_id and status = 'confirmed' and helper_id = me;
  end if;
end $$;
grant execute on function public.helper_answer(text, uuid, boolean) to anon, authenticated;

-- Admin side.
create or replace function public.admin_set_helper(p_username text, p_password text, p_name text default '')
returns void language plpgsql volatile security definer set search_path = public, extensions as $$
declare u text := lower(trim(coalesce(p_username, '')));
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  if length(coalesce(p_password, '')) < 6 then raise exception 'short_password'; end if;
  insert into public.helpers (username, pass_hash, name) values (u, crypt(p_password, gen_salt('bf')), trim(coalesce(p_name, '')))
  on conflict (username) do update set pass_hash = excluded.pass_hash, name = coalesce(nullif(excluded.name, ''), helpers.name), active = true;
  delete from public.helper_sessions where helper_id = (select id from public.helpers where username = u);
end $$;
revoke execute on function public.admin_set_helper(text, text, text) from public, anon;
grant execute on function public.admin_set_helper(text, text, text) to authenticated;

create or replace function public.admin_helper_overview()
returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  return json_build_object(
    'helpers', coalesce((select json_agg(json_build_object('id', id, 'username', username, 'name', coalesce(nullif(name, ''), username), 'active', active) order by username) from public.helpers), '[]'),
    'available', coalesce((select json_agg(json_build_object('day', a.day, 'name', coalesce(nullif(h.name, ''), h.username)) order by a.day)
      from public.helper_availability a join public.helpers h on h.id = a.helper_id where a.day >= current_date and h.active), '[]'),
    'requests', coalesce((select json_agg(json_build_object('id', r.id, 'day', r.day, 'note', r.note, 'status', r.status,
      'helper', (select coalesce(nullif(name, ''), username) from public.helpers where id = r.helper_id)) order by r.day)
      from public.help_requests r where r.day >= current_date and r.status <> 'cancelled'), '[]'));
end $$;
revoke execute on function public.admin_helper_overview() from public, anon;
grant execute on function public.admin_helper_overview() to authenticated;

create or replace function public.admin_request_help(p_day date, p_note text default '')
returns void language plpgsql volatile security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  if p_day < current_date then raise exception 'bad_day'; end if;
  if exists (select 1 from public.help_requests where day = p_day and status <> 'cancelled') then raise exception 'already_asked'; end if;
  insert into public.help_requests (day, note) values (p_day, left(trim(coalesce(p_note, '')), 300));
end $$;
revoke execute on function public.admin_request_help(date, text) from public, anon;
grant execute on function public.admin_request_help(date, text) to authenticated;

create or replace function public.admin_cancel_help_request(p_id uuid)
returns void language plpgsql volatile security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  update public.help_requests set status = 'cancelled' where id = p_id;
end $$;
revoke execute on function public.admin_cancel_help_request(uuid) from public, anon;
grant execute on function public.admin_cancel_help_request(uuid) to authenticated;

-- Helpers tab (admin): phone + last login per helper, edit / turn off / delete, richer overview.
alter table public.helpers add column if not exists phone text not null default '' check (length(phone) <= 30);
alter table public.helpers add column if not exists last_login_at timestamptz;

create or replace function public.helper_stamp_login() returns trigger language plpgsql security definer set search_path = public as $$
begin update public.helpers set last_login_at = now() where id = new.helper_id; return new; end $$;
drop trigger if exists helper_sessions_stamp on public.helper_sessions;
create trigger helper_sessions_stamp after insert on public.helper_sessions for each row execute function public.helper_stamp_login();

drop function if exists public.admin_set_helper(text, text, text);
create or replace function public.admin_set_helper(p_username text, p_password text, p_name text default '', p_phone text default '')
returns void language plpgsql volatile security definer set search_path = public, extensions as $$
declare u text := lower(trim(coalesce(p_username, '')));
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  if u !~ '^[a-z0-9._-]{2,40}$' then raise exception 'bad_username'; end if;
  if length(coalesce(p_password, '')) < 6 then raise exception 'short_password'; end if;
  insert into public.helpers (username, pass_hash, name, phone) values (u, crypt(p_password, gen_salt('bf')), trim(coalesce(p_name, '')), left(trim(coalesce(p_phone, '')), 30))
  on conflict (username) do update set pass_hash = excluded.pass_hash, name = coalesce(nullif(excluded.name, ''), helpers.name),
    phone = coalesce(nullif(excluded.phone, ''), helpers.phone), active = true;
  delete from public.helper_sessions where helper_id = (select id from public.helpers where username = u);
end $$;
revoke execute on function public.admin_set_helper(text, text, text, text) from public, anon;
grant execute on function public.admin_set_helper(text, text, text, text) to authenticated;

create or replace function public.admin_update_helper(p_id uuid, p_name text, p_phone text, p_active boolean)
returns void language plpgsql volatile security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  update public.helpers set name = left(trim(coalesce(p_name, '')), 60), phone = left(trim(coalesce(p_phone, '')), 30), active = p_active where id = p_id;
  if not p_active then
    delete from public.helper_sessions where helper_id = p_id;
    update public.help_requests set status = 'open', helper_id = null where helper_id = p_id and status = 'confirmed' and day >= current_date;
  end if;
end $$;
revoke execute on function public.admin_update_helper(uuid, text, text, boolean) from public, anon;
grant execute on function public.admin_update_helper(uuid, text, text, boolean) to authenticated;

create or replace function public.admin_delete_helper(p_id uuid)
returns void language plpgsql volatile security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  update public.help_requests set status = 'open', helper_id = null where helper_id = p_id and status = 'confirmed' and day >= current_date;
  delete from public.helpers where id = p_id;
end $$;
revoke execute on function public.admin_delete_helper(uuid) from public, anon;
grant execute on function public.admin_delete_helper(uuid) to authenticated;

create or replace function public.admin_helper_overview()
returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  return json_build_object(
    'helpers', coalesce((select json_agg(json_build_object('id', h.id, 'username', h.username, 'name', coalesce(nullif(h.name, ''), h.username), 'phone', h.phone,
        'active', h.active, 'last_login', h.last_login_at, 'created', h.created_at,
        'helped', (select count(*) from public.help_requests r where r.helper_id = h.id and r.status = 'confirmed' and r.day < current_date),
        'upcoming', coalesce((select json_agg(r.day order by r.day) from public.help_requests r where r.helper_id = h.id and r.status = 'confirmed' and r.day >= current_date), '[]'),
        'free', coalesce((select json_agg(a.day order by a.day) from public.helper_availability a where a.helper_id = h.id and a.day >= current_date), '[]')
      ) order by h.active desc, h.username) from public.helpers h), '[]'),
    'available', coalesce((select json_agg(json_build_object('day', a.day, 'name', coalesce(nullif(h.name, ''), h.username)) order by a.day)
      from public.helper_availability a join public.helpers h on h.id = a.helper_id where a.day >= current_date and h.active), '[]'),
    'requests', coalesce((select json_agg(json_build_object('id', r.id, 'day', r.day, 'note', r.note, 'status', r.status,
      'helper', (select coalesce(nullif(name, ''), username) from public.helpers where id = r.helper_id),
      'jobs', (select count(*) from public.bookings b where b.slot_date = r.day and b.status = 'approved')) order by r.day)
      from public.help_requests r where r.day >= current_date and r.status <> 'cancelled'), '[]'),
    'past', coalesce((select json_agg(json_build_object('day', r.day, 'helper', (select coalesce(nullif(name, ''), username) from public.helpers where id = r.helper_id)) order by r.day desc)
      from public.help_requests r where r.status = 'confirmed' and r.day < current_date and r.day >= current_date - 60), '[]'));
end $$;
revoke execute on function public.admin_helper_overview() from public, anon;
grant execute on function public.admin_helper_overview() to authenticated;
