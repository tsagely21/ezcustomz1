# Backend: Supabase, Stripe, Telegram

Supabase project `umvdxjnhzehcoujrishh`. Base tables, `bookings` RPCs and `is_admin()` are **not** in the repo; they live in the project. SQL files in `supabase/` are idempotent and run by hand in the SQL Editor (or via the Supabase MCP). File list: `supabase/README.md`.

## Security model
- RLS on, direct table access revoked, everything through `security definer` RPCs checking `is_admin()` (also true for `service_role`, so Edge Functions can call admin RPCs). `tighten_security.sql` revokes anon execute on admin RPCs; `hardening.sql` adds length limits + spam caps to `create_booking_request` (3 open per phone/email, 40/hour site-wide).
- Publishable anon key is public by design. **Never commit the `service_role` key**; secrets live in Supabase Edge Function secrets.
- `get_blocked_days` returns dates only; notes stay admin-only.

## Bookings
- Statuses: `pending`, `approved`, `declined`, `cancelled`. Approved blocks the whole day publicly.
- `reject_blocked_booking` before-insert trigger raises `day_blocked`; site surfaces `slot_taken`, `day_blocked`, `too_many_requests`.
- Squeeze-ins (`squeeze.sql`): `bookings.squeeze`; a squeeze-in can share a day whose confirmed work is ambient lighting only, max one per day. Every "is this day taken" check goes through `day_taken(day, squeeze, except_id)`; two partial unique indexes back it up.
- Help days (`help_days.sql`): `help_days` table; `day_cap(day)` = 2 on a help day, else 1. `day_taken` (regular) = confirmed jobs >= cap; `day_held` = a hold exists and holds + confirmed >= cap. Each confirmed regular job gets `bookings.slot` 1 or 2 (`assign_slot` trigger); unique index `bookings_one_per_slot (slot_date, slot)` replaced `bookings_one_approved_per_day`. `get_taken_days` / `get_held_days` return only full days, so the quote page needs no change; `get_squeeze_days` skips days with room. Admin: `admin_list_help_days()`, `admin_set_help_day(p_day,p_on)` (refuses `day_has_two` while 2 jobs/holds are on it; renumbers the remaining job to slot 1).
- Cancelling an approved booking copies the day into `blocked_days` (owner releases it in Days off).

## Helpers — `helpers.sql`, `helper.html`
- Tables `helpers` (bcrypt `pass_hash`), `helper_sessions` (sha256 of a random token; 30 days; token in `localStorage.ezhelp`), `helper_login_tries` (8 bad tries per username / 15 min -> `too_many_tries`), `helper_availability`, `help_requests` (`open`/`confirmed`/`cancelled`, one live per day).
- Helper RPCs (anon, token checked by `helper_from_token`): `helper_login`, `helper_logout`, `helper_get` (free days, open requests, own confirmed days + approved jobs: first name, service, drop-off, quote lines minus contact/price/estimate lines), `helper_set_available`, `helper_answer` (accept = first helper wins; drop = reopens).
- Pay (`helper_pay.sql`): `helper_pay` (helper, day, cents; one amount per day). `admin_set_helper_pay(helper,day,cents)` (null/0 clears), `admin_list_helper_pay()`, `helper_get_pay(token)` (own pay only). Weeks run Sunday to Saturday, totals are added up in the page. `admin_delete_helper` refuses (`has_pay`) once pay is saved, so tax records stay; re-run `helper_pay.sql` after `helpers.sql`.
- `helpers.phone`, `last_login_at` (set by a trigger on new sessions).
- Admin RPCs: `admin_set_helper(user,pass,name,phone)` (add or reset; logs them out), `admin_update_helper(id,name,phone,active)` (turning off logs out + reopens their days), `admin_delete_helper(id)`, `admin_helper_overview()` (helpers with helped/upcoming/free, requests with job count, last 60 days), `admin_request_help(day,note)`, `admin_cancel_help_request(id)`. Taking a request does not mark a help day (two-job capacity); the owner still does that.
- Logins: `mike`. Never put passwords in the repo.

## Deposits (Stripe) — `deposits.sql`, `supabase/STRIPE_SETUP.md`
- Flow: request (`pending`/`pay_status=none`) -> `admin_send_deposit_link` sets `estimate_cents`, `deposit_cents`, `hold_until`, `pay_token` (`awaiting`, day held via `get_held_days`) -> `pay.html?t=<token>` (accept terms) -> Edge Function `create-checkout` -> Stripe -> `stripe-webhook` -> `deposit_mark_paid` (`approved`/`paid`). `pay.html&s=done` polls `get_deposit_request`; never trusts the redirect.
- Owner reviews every quote before any deposit (instant pay-after-quote was tried and removed; don't re-add).
- Only the signature-verified webhook confirms. `stripe_events` + `payment_intent_id` = idempotent; `lock_day()` advisory lock + `bookings_reject_held` / `bookings_guard_held` stop double booking. Late/duplicate payments -> `pay_status='conflict'`.
- Refunds in Stripe Dashboard; `charge.refunded` only records them. Payment methods come from Dashboard settings (API rejects `payment_method_types`). Functions use `npm:stripe@22.6.2`.
- `admin_reschedule` moves confirmed/conflict bookings (old day -> Days off) and unpaid ones (`none`/`awaiting`: date and hold move, stay pending).
- Terms (`terms.html`, `get_deposit_terms`): published versions immutable; each acceptance snapshots text into `deposit_agreements`. Active: v3 (sec. 4: no liability for damage once deposit is paid, except our gross negligence/intentional misconduct; short checkbox).
- **Test mode only** until secret `STRIPE_ALLOW_LIVE=true`.

## Materials — `materials.sql`
- `materials` rows per item per job (`ordered_at` null = to order, `auto` = from quote). `bookings_materials` trigger adds parts when `pay_status` becomes `paid` (wrapped so it can never block the webhook).
- `materials_for(service, selections)` maps quote options -> items: starlight kit by star count (skipped if "Customer supplies kit"), Suede wrap, Shooting star kit, Suede sunvisors, Sunroof LED strips (standard/panoramic), Ambient lighting kit, "Speaker rack: <style>" / "Speaker box: <placement>", Custom logo. Update it when quote option wording changes.

## Telegram bot — `telegram.sql`, `functions/telegram-bot`, `supabase/TELEGRAM_SETUP.md`
- @ezcustomz_bot. Cards also have "👥 We'll have help that day" (toggles `admin_set_help_day`; hidden until `help_days.sql` is run). Insert trigger (`pg_net`) pings the function once per booking (`tg_notified_at`). Buttons: Send link (form's estimate/deposit, 48 h hold, `admin_send_deposit_link` + `send-deposit-link` email) / Change price (reply `1200 300`) / Decline; `/pending` re-lists; `/id` shows ids.
- Cards go to `TELEGRAM_CHAT_ID` (private or group); only `TELEGRAM_ADMIN_IDS` (default = chat id) can act, inside that chat. Webhook secret = SHA-256 of `<token>:ez-hook`.
- "📱 Text it from my phone" opens `text.html#p=<phone>&b=<msg>` (fragment never hits a server), which opens the phone's Messages app (Telegram buttons can't open `sms:`).

## Emails
Owner: FormSubmit. Customer: Resend via `send-deposit-link` if configured, else FormSubmit `_autoresponse`.
