-- Helper pay: what the admin pays each helper per day. Week and year totals are added up on the page (weeks run Sunday to Saturday).
-- Run once in Supabase SQL Editor, after helpers.sql. Safe to run again (re-run after helpers.sql, which also defines admin_delete_helper).

create table if not exists public.helper_pay (
  helper_id uuid not null references public.helpers(id) on delete restrict, -- pay history is kept for taxes
  day date not null,
  cents integer not null check (cents between 1 and 1000000),
  updated_at timestamptz not null default now(),
  primary key (helper_id, day)
);
alter table public.helper_pay enable row level security;
revoke all on public.helper_pay from anon, authenticated;

-- Null or 0 clears the day.
create or replace function public.admin_set_helper_pay(p_helper uuid, p_day date, p_cents integer)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  if p_day is null or p_day < date '2020-01-01' or p_day > current_date + 400 or p_cents < 0 or p_cents > 1000000 then raise exception 'bad_pay'; end if;
  if coalesce(p_cents, 0) = 0 then delete from public.helper_pay where helper_id = p_helper and day = p_day; return; end if;
  insert into public.helper_pay (helper_id, day, cents) values (p_helper, p_day, p_cents)
  on conflict (helper_id, day) do update set cents = excluded.cents, updated_at = now();
end $$;
revoke execute on function public.admin_set_helper_pay(uuid, date, integer) from public, anon;
grant execute on function public.admin_set_helper_pay(uuid, date, integer) to authenticated;

create or replace function public.admin_list_helper_pay()
returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  return coalesce((select json_agg(json_build_object('helper', helper_id, 'day', day, 'cents', cents) order by day) from public.helper_pay), '[]');
end $$;
revoke execute on function public.admin_list_helper_pay() from public, anon;
grant execute on function public.admin_list_helper_pay() to authenticated;

-- A helper sees only their own pay.
create or replace function public.helper_get_pay(p_token text)
returns json language plpgsql stable security definer set search_path = public, extensions as $$
declare me uuid := public.helper_from_token(p_token);
begin
  return coalesce((select json_agg(json_build_object('day', day, 'cents', cents) order by day) from public.helper_pay where helper_id = me), '[]');
end $$;
revoke execute on function public.helper_get_pay(text) from public;
grant execute on function public.helper_get_pay(text) to anon, authenticated;

-- Same as helpers.sql, plus: refuse while there is pay history (turn the login off instead).
create or replace function public.admin_delete_helper(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  if exists (select 1 from public.helper_pay where helper_id = p_id) then raise exception 'has_pay'; end if;
  update public.help_requests set status = 'open', helper_id = null where helper_id = p_id and status = 'confirmed' and day >= current_date;
  delete from public.helpers where id = p_id;
end $$;
revoke execute on function public.admin_delete_helper(uuid) from public, anon;
grant execute on function public.admin_delete_helper(uuid) to authenticated;
