-- ============================================================
-- Roomeet — 0007_checkin.sql
-- Check-in: a shared one-word code per match, a soft window, and
-- arrived-sync between the two duos (CLAUDE.md §7 step 8).
--
-- The check_in TABLE already exists (0001_init), is RLS'd to match
-- participants (0002_rls), and is in the realtime publication (0004).
-- What was missing is the WRITE path, and it cannot live in the client:
-- `arrived` is a single jsonb keyed by duo_id, so two clients doing
-- read-modify-write would clobber each other's key when both duos tap
-- "I'm here" in the same instant. These functions do the merge inside
-- one locked statement instead.
--
-- No expiry job: the window is SOFT (§7 step 8, "Zero pressure"), so a
-- late arrival still checks in. `status` only ever moves open -> complete
-- here; nothing writes 'expired' (the no-show/penalty cron is §11
-- out-of-scope and flag-gated).
-- ============================================================

-- ----------------------------------------------------------------
-- At most ONE open check-in per match. Both members may tap "Check in"
-- at once; the partial unique index makes the second insert a no-op
-- conflict instead of a second code, so the duos can't end up holding
-- two different words.
-- ----------------------------------------------------------------
create unique index if not exists check_in_one_open_per_match
  on public.check_in (match_id)
  where status = 'open';

-- ----------------------------------------------------------------
-- The shared word. Short, readable aloud across a cafe table, no
-- ambiguous letters — the pair says it to each other, they don't type
-- it from a screenshot.
-- ----------------------------------------------------------------
create or replace function public.gen_check_in_code()
returns text
language sql
volatile
set search_path = public
as $$
  select (array[
    'PINE','OAK','MAPLE','CEDAR','BIRCH','ASPEN','WILLOW','JUNIPER',
    'HARPER','MIDWAY','QUAD','KENWOOD','HYDE','REGENT','ELM','LARCH'
  ])[1 + floor(random() * 16)::int];
$$;

-- ----------------------------------------------------------------
-- Open (or join) the check-in for a match.
-- Idempotent: whoever taps first mints the code, everyone else gets
-- that same row back. Safe to call on every sheet open.
-- ----------------------------------------------------------------
create or replace function public.open_check_in(p_match_id uuid)
returns public.check_in
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row public.check_in;
begin
  if not public.is_match_participant(p_match_id) then
    raise exception 'not_participant';
  end if;

  select * into v_row
  from public.check_in
  where match_id = p_match_id and status = 'open'
  limit 1;

  if v_row.id is not null then
    return v_row;
  end if;

  insert into public.check_in (match_id, code)
  values (p_match_id, public.gen_check_in_code())
  on conflict (match_id) where status = 'open' do nothing
  returning * into v_row;

  -- Lost the race to the other member: read their row.
  if v_row.id is null then
    select * into v_row
    from public.check_in
    where match_id = p_match_id and status = 'open'
    limit 1;
  end if;

  return v_row;
end;
$$;

-- ----------------------------------------------------------------
-- Mark the caller's duo as arrived, after checking the code.
--
-- `for update` on the open row serialises concurrent arrivals, so the
-- jsonb merge can't drop the other duo's key. Flips status to
-- 'complete' once BOTH duos are in — that transition is what the other
-- phone sees over Realtime.
--
-- Raises machine-readable tokens ('wrong_code', 'no_open_checkin',
-- 'not_participant'); the client maps them to copy. A wrong code is
-- ordinary user input, so it must be judged here, not on the device.
-- ----------------------------------------------------------------
create or replace function public.checkin_arrive(p_match_id uuid, p_code text)
returns public.check_in
language plpgsql
security definer
set search_path = public
as $$
declare
  v_duo     uuid;
  v_other   uuid;
  v_row     public.check_in;
  v_arrived jsonb;
begin
  if not public.is_match_participant(p_match_id) then
    raise exception 'not_participant';
  end if;

  -- Which duo in this match is the caller on?
  select d.id into v_duo
  from public.match m
  join public.duo_profile d
    on d.id = m.duo_a or d.id = m.duo_b
  where m.id = p_match_id
    and (d.member_a = auth.uid() or d.member_b = auth.uid())
  limit 1;

  if v_duo is null then
    raise exception 'not_participant';
  end if;

  select case when m.duo_a = v_duo then m.duo_b else m.duo_a end
  into v_other
  from public.match m
  where m.id = p_match_id;

  select * into v_row
  from public.check_in
  where match_id = p_match_id and status = 'open'
  limit 1
  for update;

  if v_row.id is null then
    raise exception 'no_open_checkin';
  end if;

  if upper(btrim(p_code)) <> upper(btrim(v_row.code)) then
    raise exception 'wrong_code';
  end if;

  v_arrived := v_row.arrived || jsonb_build_object(v_duo::text, true);

  update public.check_in
     set arrived = v_arrived,
         status  = case
                     when coalesce(v_arrived ->> v_other::text, 'false') = 'true'
                       then 'complete'
                     else status
                   end
   where id = v_row.id
   returning * into v_row;

  return v_row;
end;
$$;

-- ----------------------------------------------------------------
-- Both functions are security definer so they can resolve duo
-- membership, but each asserts is_match_participant() first, so a
-- caller can still only touch a match they are actually in.
-- ----------------------------------------------------------------
grant execute on function public.open_check_in(uuid)            to authenticated;
grant execute on function public.checkin_arrive(uuid, text)     to authenticated;
grant execute on function public.gen_check_in_code()            to authenticated;
