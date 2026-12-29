-- ============================================================
-- Roomeet — 0012_meetup_spot.sql
-- A match can pin a public meetup VENUE (picked from Apple Maps in chat).
--
-- PRIVACY (§4.2 "No GPS storage"): these columns hold a VENUE's public
-- coordinates, never a user's position. The check-in "are you near the
-- spot?" comparison runs on-device; the phone's location never leaves it.
-- ============================================================

alter table public.match
  add column if not exists meetup_name    text,
  add column if not exists meetup_address text,
  add column if not exists meetup_lat     double precision,
  add column if not exists meetup_lng     double precision,
  add column if not exists meetup_set_by  uuid references public.app_user (id) on delete set null,
  add column if not exists meetup_set_at  timestamptz;

do $$
begin
  alter table public.match
    add constraint match_meetup_coords_valid check (
      (meetup_lat is null and meetup_lng is null)
      or (meetup_lat between -90 and 90 and meetup_lng between -180 and 180)
    );
exception when duplicate_object then null;
end $$;

-- ----------------------------------------------------------------
-- set_meetup_spot : either participant pins / changes the venue.
-- Also posts a chat line so both duos see it live in the thread.
-- ----------------------------------------------------------------
create or replace function public.set_meetup_spot(
  p_match_id uuid,
  p_name     text,
  p_address  text,
  p_lat      double precision,
  p_lng      double precision
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_name text := left(btrim(coalesce(p_name, '')), 120);
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if not public.is_match_participant(p_match_id) then
    raise exception 'not a participant in that match' using errcode = '42501';
  end if;
  if not exists (select 1 from public.match where id = p_match_id and status = 'active') then
    raise exception 'match is not active' using errcode = '22023';
  end if;
  if v_name = '' then
    raise exception 'spot name required' using errcode = '22023';
  end if;
  if p_lat is null or p_lng is null
     or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
    raise exception 'invalid coordinates' using errcode = '22023';
  end if;

  update public.match
  set meetup_name    = v_name,
      meetup_address = left(btrim(coalesce(p_address, '')), 240),
      meetup_lat     = p_lat,
      meetup_lng     = p_lng,
      meetup_set_by  = auth.uid(),
      meetup_set_at  = now()
  where id = p_match_id;

  insert into public.chat_message (match_id, sender_user_id, body)
  values (p_match_id, auth.uid(), '📍 Meetup spot: ' || v_name);
end;
$$;

revoke execute on function public.set_meetup_spot(uuid, text, text, double precision, double precision) from anon, public;
grant  execute on function public.set_meetup_spot(uuid, text, text, double precision, double precision) to authenticated;
