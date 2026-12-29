-- ============================================================
-- Roomeet — 0009_checkin_two_codes.sql
-- Check-in v2: one secret code PER DUO, exchanged in person.
--
-- 0007 gave both duos the same word and showed it on both phones, so
-- each phone could type the word it was already displaying — the
-- check-in proved nothing. Now each duo sees only its OWN code and
-- must enter the OTHER duo's, which it can only learn face to face.
--
-- Where the secret lives matters:
--   * check_in is readable by both duos (0002) and is broadcast over
--     Realtime (0004), so it must NOT hold a code. check_in.code stays
--     for back-compat but new rows leave it NULL.
--   * check_in_code holds one row per duo, readable only by that
--     duo's members, never published to Realtime.
--
-- Also fixed here:
--   * 0002's checkin_write policy let a participant UPDATE check_in
--     directly (set arrived / status='complete'), skipping the code.
--     Dropped — all writes go through the security-definer functions.
--   * Wrong codes are counted per duo; after 8 the duo is locked out of
--     that check-in, so a 64-word list can't simply be brute-forced.
--   * Reopening the sheet after completion returned a NEW check-in
--     (no open row -> mint). It now returns the completed row.
--   * An accidental early tap left a stale open row forever. An open
--     check-in nobody arrived at within 6 hours is expired and re-minted.
-- ============================================================

-- ----------------------------------------------------------------
-- The per-duo secrets.
-- ----------------------------------------------------------------
create table if not exists public.check_in_code (
  check_in_id     uuid not null references public.check_in (id) on delete cascade,
  duo_id          uuid not null references public.duo_profile (id) on delete cascade,
  code            text not null,
  failed_attempts int  not null default 0,
  primary key (check_in_id, duo_id)
);

alter table public.check_in_code enable row level security;

-- Read your own duo's code only. No write policies: the functions below
-- (security definer) are the only writers.
drop policy if exists check_in_code_read_own on public.check_in_code;
create policy check_in_code_read_own on public.check_in_code
  for select using (public.is_duo_member(duo_id));

-- ----------------------------------------------------------------
-- check_in no longer carries the code; clients may no longer write it.
-- ----------------------------------------------------------------
alter table public.check_in alter column code drop not null;

drop policy if exists checkin_write on public.check_in;

-- ----------------------------------------------------------------
-- Bigger word list: short, readable aloud across a table, no
-- look-alikes or homophone traps. Server-only.
-- ----------------------------------------------------------------
create or replace function public.gen_check_in_code()
returns text
language sql
volatile
set search_path = public
as $$
  select w[1 + floor(random() * array_length(w, 1))::int]
  from (select array[
    'PINE','OAK','MAPLE','CEDAR','BIRCH','ASPEN','WILLOW','JUNIPER',
    'HARPER','MIDWAY','QUAD','KENWOOD','HYDE','REGENT','ELM','LARCH',
    'RIVER','LAKE','CANYON','MEADOW','HARBOR','ISLAND','SUMMIT','VALLEY',
    'TIGER','OTTER','FALCON','BADGER','RAVEN','BISON','MOOSE','PANDA',
    'LEMON','MANGO','PEACH','OLIVE','GINGER','COCOA','HONEY','BAGEL',
    'COMET','ORBIT','ROCKET','PLANET','LUNAR','SOLAR','NOVA','ATLAS',
    'PIANO','BANJO','VIOLIN','TRUMPET','DRUM','CELLO','GUITAR','FLUTE',
    'COBALT','AMBER','CORAL','IVORY','INDIGO','SCARLET','SILVER','JADE'
  ]::text[] as w) t;
$$;

revoke execute on function public.gen_check_in_code() from authenticated, anon, public;

-- ----------------------------------------------------------------
-- Open (or join) the check-in for a match. Idempotent.
-- ----------------------------------------------------------------
create or replace function public.open_check_in(p_match_id uuid)
returns public.check_in
language plpgsql
security definer
set search_path = public
as $$
declare
  v_match  public.match;
  v_row    public.check_in;
  v_code_a text;
  v_code_b text;
begin
  if not public.is_match_participant(p_match_id) then
    raise exception 'not_participant';
  end if;

  select * into v_match from public.match where id = p_match_id;
  if v_match.status <> 'active' then
    raise exception 'match_inactive';
  end if;

  select * into v_row
  from public.check_in
  where match_id = p_match_id and status = 'open'
  limit 1;

  if v_row.id is not null then
    -- Stale accidental tap: nobody came within 6h. Retire it and re-mint.
    if v_row.opened_at < now() - interval '6 hours'
       and v_row.arrived = '{}'::jsonb then
      update public.check_in set status = 'expired' where id = v_row.id;
    else
      return v_row;
    end if;
  else
    -- Already done? Show the finished check-in, don't start another.
    select * into v_row
    from public.check_in
    where match_id = p_match_id
    order by opened_at desc
    limit 1;

    if v_row.id is not null and v_row.status = 'complete' then
      return v_row;
    end if;
  end if;

  v_row := null;

  insert into public.check_in (match_id, code)
  values (p_match_id, null)
  on conflict (match_id) where status = 'open' do nothing
  returning * into v_row;

  if v_row.id is null then
    -- Lost the race to the other side: their row (and codes) win.
    select * into v_row
    from public.check_in
    where match_id = p_match_id and status = 'open'
    limit 1;
    return v_row;
  end if;

  v_code_a := public.gen_check_in_code();
  loop
    v_code_b := public.gen_check_in_code();
    exit when v_code_b <> v_code_a;
  end loop;

  insert into public.check_in_code (check_in_id, duo_id, code) values
    (v_row.id, v_match.duo_a, v_code_a),
    (v_row.id, v_match.duo_b, v_code_b);

  return v_row;
end;
$$;

-- ----------------------------------------------------------------
-- Mark the caller's duo arrived by entering the OTHER duo's code.
--
-- Returns jsonb { "result": ..., "check_in": <row> } with result one of
-- 'ok' | 'wrong_code' | 'locked' | 'already_arrived'. A wrong code is
-- RETURNED, not raised, so the failed_attempts bump commits.
-- Raises only 'not_participant', 'match_inactive', 'no_open_checkin'.
-- ----------------------------------------------------------------
drop function if exists public.checkin_arrive(uuid, text);

create function public.checkin_arrive(p_match_id uuid, p_code text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_match    public.match;
  v_duo      uuid;
  v_other    uuid;
  v_row      public.check_in;
  v_mine     public.check_in_code;
  v_theirs   text;
  v_arrived  jsonb;
begin
  if not public.is_match_participant(p_match_id) then
    raise exception 'not_participant';
  end if;

  select * into v_match from public.match where id = p_match_id;
  if v_match.status <> 'active' then
    raise exception 'match_inactive';
  end if;

  select d.id into v_duo
  from public.duo_profile d
  where d.id in (v_match.duo_a, v_match.duo_b)
    and (d.member_a = auth.uid() or d.member_b = auth.uid())
  limit 1;

  if v_duo is null then
    raise exception 'not_participant';
  end if;

  v_other := case when v_match.duo_a = v_duo then v_match.duo_b else v_match.duo_a end;

  select * into v_row
  from public.check_in
  where match_id = p_match_id and status = 'open'
  limit 1
  for update;

  if v_row.id is null then
    raise exception 'no_open_checkin';
  end if;

  if coalesce(v_row.arrived ->> v_duo::text, 'false') = 'true' then
    return jsonb_build_object('result', 'already_arrived', 'check_in', to_jsonb(v_row));
  end if;

  select * into v_mine
  from public.check_in_code
  where check_in_id = v_row.id and duo_id = v_duo
  for update;

  if v_mine.failed_attempts >= 8 then
    return jsonb_build_object('result', 'locked', 'check_in', to_jsonb(v_row));
  end if;

  select code into v_theirs
  from public.check_in_code
  where check_in_id = v_row.id and duo_id = v_other;

  if v_theirs is null or upper(btrim(coalesce(p_code, ''))) <> upper(btrim(v_theirs)) then
    update public.check_in_code
       set failed_attempts = failed_attempts + 1
     where check_in_id = v_row.id and duo_id = v_duo;
    return jsonb_build_object('result', 'wrong_code', 'check_in', to_jsonb(v_row));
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

  return jsonb_build_object('result', 'ok', 'check_in', to_jsonb(v_row));
end;
$$;

grant execute on function public.open_check_in(uuid)        to authenticated;
grant execute on function public.checkin_arrive(uuid, text) to authenticated;
