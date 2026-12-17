-- Help days: on a day the owner marks "help coming" in the admin panel, two regular jobs can be confirmed instead of one.
-- Every other day stays at one job. Customers see a help day as open until it has two jobs (or holds for them).
-- Run once in Supabase SQL Editor, after squeeze.sql and deposits.sql. Safe to run again. If squeeze.sql or deposits.sql is ever re-run, run this file again after it
-- (they redefine day_taken / day_held and squeeze.sql recreates the old one-per-day index).

create table if not exists public.help_days (
  day date primary key,
  created_at timestamptz not null default now()
);
alter table public.help_days enable row level security;
revoke all on public.help_days from anon, authenticated;

-- How many regular jobs a day can take.
create or replace function public.day_cap(p_day date)
returns int language sql stable security definer set search_path = public as $$
  select case when exists (select 1 from public.help_days h where h.day = p_day) then 2 else 1 end;
$$;
revoke execute on function public.day_cap(date) from public, anon, authenticated;

-- Each confirmed regular job sits in slot 1, or slot 2 on a help day. The unique index is the hard limit
-- (replaces bookings_one_approved_per_day, which allowed only one per day).
alter table public.bookings add column if not exists slot smallint not null default 1;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'bookings_slot_chk') then
    alter table public.bookings add constraint bookings_slot_chk check (slot in (1, 2));
  end if;
end $$;
create unique index if not exists bookings_one_per_slot on public.bookings (slot_date, slot) where status = 'approved' and not squeeze;
drop index if exists public.bookings_one_approved_per_day;

create or replace function public.assign_slot()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'approved' and not new.squeeze
     and (tg_op = 'INSERT' or old.status is distinct from 'approved' or old.slot_date is distinct from new.slot_date or old.squeeze) then
    new.slot := case when public.day_cap(new.slot_date) >= 2 and exists (select 1 from public.bookings b where b.slot_date = new.slot_date
      and b.status = 'approved' and not b.squeeze and b.slot = 1 and b.id is distinct from new.id) then 2 else 1 end;
  end if;
  return new;
end $$;
drop trigger if exists bookings_assign_slot on public.bookings;
create trigger bookings_assign_slot before insert or update on public.bookings for each row execute function public.assign_slot();

-- Is p_day unavailable? Regular: confirmed jobs already at the day's cap. Squeeze-in: unchanged (a squeeze-in or anything besides ambient-only).
create or replace function public.day_taken(p_day date, p_squeeze boolean, p_except uuid default null)
returns boolean language sql stable security definer set search_path = public as $$
  select case when p_squeeze then exists (select 1 from public.bookings b where b.slot_date = p_day and b.status = 'approved'
      and b.id is distinct from p_except and (b.squeeze or b.service <> 'Ambient lighting'))
    else (select count(*) from public.bookings b where b.slot_date = p_day and b.status = 'approved'
      and b.id is distinct from p_except) >= public.day_cap(p_day) end;
$$;
revoke execute on function public.day_taken(date, boolean, uuid) from public, anon, authenticated;

-- Is p_day held for someone else's deposit? Only when a hold exists and holds + confirmed jobs fill the day.
create or replace function public.day_held(p_day date, p_except uuid default null)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.bookings b where b.slot_date = p_day and b.status = 'pending' and b.pay_status = 'awaiting'
      and b.hold_until > now() and b.id is distinct from p_except)
    and (select count(*) from public.bookings b where b.slot_date = p_day and b.id is distinct from p_except
      and (b.status = 'approved' or (b.status = 'pending' and b.pay_status = 'awaiting' and b.hold_until > now()))) >= public.day_cap(p_day);
$$;

-- Public: full days only (a help day with one job is still open).
create or replace function public.get_taken_days(from_date date, to_date date)
returns table(slot_date date) language sql stable security definer set search_path = public as $$
  select b.slot_date from public.bookings b
  where b.status = 'approved' and b.slot_date between from_date and least(to_date, from_date + 120)
  group by b.slot_date having count(*) >= public.day_cap(b.slot_date) order by 1;
$$;

-- Public: days a deposit hold fills up.
create or replace function public.get_held_days(from_date date, to_date date)
returns table(day date) language sql stable security definer set search_path = public as $$
  select distinct b.slot_date from public.bookings b
  where b.status = 'pending' and b.pay_status = 'awaiting' and b.hold_until > now()
    and b.slot_date between from_date and to_date and public.day_held(b.slot_date) order by 1;
$$;

-- Public: squeeze-in days, now only when the day is otherwise full (a help day with room takes a regular booking instead).
create or replace function public.get_squeeze_days(from_date date, to_date date)
returns table(day date) language sql stable security definer set search_path = public as $$
  select b.slot_date from public.bookings b
  where b.status = 'approved' and b.slot_date between from_date and least(to_date, from_date + 120)
    and not exists (select 1 from public.blocked_days d where d.day = b.slot_date)
    and not public.day_held(b.slot_date) and public.day_taken(b.slot_date, false)
  group by b.slot_date having bool_and(b.service = 'Ambient lighting' and not b.squeeze) order by 1;
$$;

-- Admin: upcoming help days.
create or replace function public.admin_list_help_days()
returns setof public.help_days language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  return query select * from public.help_days where day >= current_date - 1 order by day;
end $$;

-- Admin: mark or unmark a day. Unmarking is refused while two regular jobs (confirmed or held) are on it.
create or replace function public.admin_set_help_day(p_day date, p_on boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  if p_day is null or p_day < (now() at time zone 'America/Chicago')::date then raise exception 'invalid_date'; end if;
  perform public.lock_day(p_day);
  if p_on then
    insert into public.help_days(day) values (p_day) on conflict do nothing;
    return;
  end if;
  if (select count(*) from public.bookings b where b.slot_date = p_day and not b.squeeze
      and (b.status = 'approved' or (b.status = 'pending' and b.pay_status = 'awaiting' and b.hold_until > now()))) > 1 then
    raise exception 'day_has_two';
  end if;
  delete from public.help_days where day = p_day;
  update public.bookings set slot = 1 where slot_date = p_day and status = 'approved' and not squeeze and slot <> 1;
end $$;

revoke all on function public.admin_list_help_days() from public;
revoke all on function public.admin_set_help_day(date, boolean) from public;
grant execute on function public.admin_list_help_days() to authenticated;
grant execute on function public.admin_set_help_day(date, boolean) to authenticated;

-- Confirm without deposit: unchanged except it now waits on the day lock like the other paths.
create or replace function public.approve_booking(p_id uuid)
returns public.bookings language plpgsql security definer set search_path = public as $$
declare b public.bookings;
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  select * into b from public.bookings where id = p_id for update;
  if not found then raise exception 'not_found'; end if;
  if b.status <> 'pending' then raise exception 'not_pending'; end if;
  perform public.lock_day(b.slot_date);
  if public.day_taken(b.slot_date, b.squeeze, b.id) then raise exception 'slot_taken'; end if;
  begin
    update public.bookings set status = 'approved', decided_at = now() where id = p_id returning * into b;
  exception when unique_violation then
    raise exception 'slot_taken';
  end;
  return b;
end $$;

notify pgrst, 'reload schema';
