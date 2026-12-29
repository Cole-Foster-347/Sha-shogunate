-- ============================================================
-- Roomeet — 0010_checkin_lock_cooldown.sql
-- 0009 locked a duo out after 8 wrong codes — permanently for that
-- check-in, since the 6-hour expiry only applies while nobody has
-- arrived. One duo fat-fingering could strand the other duo's arrival.
--
-- Now the lock is a cooldown: 15 minutes after the LAST wrong attempt
-- the counter resets. Still caps guessing (8 tries / 15 min against a
-- 64-word list); a typo-prone duo just waits. Contract unchanged.
-- ============================================================

alter table public.check_in_code
  add column if not exists last_failed_at timestamptz;

-- ----------------------------------------------------------------
-- Mark the caller's duo arrived by entering the OTHER duo's code.
--
-- Returns jsonb { "result": ..., "check_in": <row> } with result one of
-- 'ok' | 'wrong_code' | 'locked' | 'already_arrived'. A wrong code is
-- RETURNED, not raised, so the failed_attempts bump commits.
-- Raises only 'not_participant', 'match_inactive', 'no_open_checkin'.
-- ----------------------------------------------------------------
-- 0010: 'locked' now means "wait out the cooldown", not forever.
create or replace function public.checkin_arrive(p_match_id uuid, p_code text)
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
    if v_mine.last_failed_at is not null
       and v_mine.last_failed_at > now() - interval '15 minutes' then
      return jsonb_build_object('result', 'locked', 'check_in', to_jsonb(v_row));
    end if;
    -- Cooldown served: start a fresh round of attempts.
    update public.check_in_code
       set failed_attempts = 0
     where check_in_id = v_row.id and duo_id = v_duo;
  end if;

  select code into v_theirs
  from public.check_in_code
  where check_in_id = v_row.id and duo_id = v_other;

  if v_theirs is null or upper(btrim(coalesce(p_code, ''))) <> upper(btrim(v_theirs)) then
    update public.check_in_code
       set failed_attempts = failed_attempts + 1,
           last_failed_at  = now()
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
