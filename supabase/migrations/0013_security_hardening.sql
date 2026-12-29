-- ============================================================
-- Roomeet — 0013_security_hardening.sql
-- Closes the write/read holes a code sweep found in 0002/0004/0005/0006.
-- RLS policies alone could not express most of these (a WITH CHECK can't
-- see the OLD row, and a policy can't limit which COLUMNS change), so the
-- pattern here is:
--
--   * column-level UPDATE grants  -> which columns a client may touch at all
--   * USING / WITH CHECK          -> which rows, and which resulting values
--   * security-definer functions  -> the only path for privileged writes
--     (duo creation, invite accept, active duo, match lifecycle)
--
-- Security-definer functions run as the owner, so column grants and RLS
-- below never get in the way of 0007–0012's RPCs or the 0004 triggers.
--
--  1. match            clients may only move status active -> cancelled
--  2. duo_profile      no direct INSERT (invite accept only); members may
--                      update bio / photos / active_week only
--  3. duo_invite       read own invites only; accept via accept_duo_invite()
--  4. storage          other users may read photos of ACTIVE, non-blocked duos
--  5. block            enforced server-side (reads, likes, triggers, matches)
--  6. like_intent      no self/own/inactive/blocked targets
--  7. chat_message     only into an ACTIVE match
--  8. report           evidence survives leave_duo / account deletion
--  9. rematch          a match consumes the pair's likes (7-day guard kept)
-- 10. 0004 triggers    advisory lock per duo pair (no lost duo_like/match)
-- 11. app_user         clients may update `name` only
-- ============================================================


-- ================================================================
-- Shared helpers
-- ================================================================

-- Stable advisory-lock key for an unordered duo pair.
create or replace function public.duo_pair_lock_key(p_a uuid, p_b uuid)
returns bigint
language sql
immutable
as $$
  select hashtext(least(p_a, p_b)::text || ':' || greatest(p_a, p_b)::text)::bigint;
$$;

-- Is there a block between these two duos, in either direction?
-- Internal: block rows are only readable by the blocker, so this must be
-- security definer. Not exposed to clients (it would let anyone probe
-- arbitrary pairs); use blocked_with_me() from policies instead.
create or replace function public.is_blocked_between(p_duo1 uuid, p_duo2 uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.block b
    where (b.blocker_duo_id = p_duo1 and b.blocked_duo_id = p_duo2)
       or (b.blocker_duo_id = p_duo2 and b.blocked_duo_id = p_duo1)
  );
$$;

revoke execute on function public.is_blocked_between(uuid, uuid) from anon, authenticated, public;

-- Is p_duo in a block relationship (either direction) with ANY duo the
-- caller belongs to? Caller-relative, so safe to call from RLS.
create or replace function public.blocked_with_me(p_duo uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.duo_profile mine
    join public.block b
      on (b.blocker_duo_id = mine.id and b.blocked_duo_id = p_duo)
      or (b.blocked_duo_id = mine.id and b.blocker_duo_id = p_duo)
    where mine.member_a = auth.uid() or mine.member_b = auth.uid()
  );
$$;

revoke execute on function public.blocked_with_me(uuid) from anon, public;
grant  execute on function public.blocked_with_me(uuid) to authenticated;

-- May the caller see this duo (profile row + photos)?
--   members: always; everyone else: ACTIVE and not blocked with any of my duos.
create or replace function public.can_view_duo(p_duo uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.duo_profile d
    where d.id = p_duo
      and (
        d.member_a = auth.uid() or d.member_b = auth.uid()
        or (d.status = 'active' and not public.blocked_with_me(d.id))
      )
  );
$$;

revoke execute on function public.can_view_duo(uuid) from anon, public;
grant  execute on function public.can_view_duo(uuid) to authenticated;


-- ================================================================
-- 11. app_user — clients may update `name` only.
-- active_duo_id goes through set_active_duo() (0011) / accept_duo_invite()
-- (below), which check membership. email and id are never client-writable.
-- ================================================================
revoke update on public.app_user from anon, authenticated;
grant  update (name) on public.app_user to authenticated;

drop policy if exists app_user_self_update on public.app_user;
create policy app_user_self_update on public.app_user
  for update using (id = auth.uid())
  with check (id = auth.uid());


-- ================================================================
-- 2. duo_profile
--   INSERT: no direct insert. 0002's policy let anyone create a duo with
--           ANY other user as partner, without consent. Duos are created
--           only by accept_duo_invite() (security definer, below).
--   UPDATE: members only, and only bio / photos / active_week (edit duo,
--           photo add/remove, weekly reset). member_a/member_b,
--           reliability_score and status are server-owned (leave_duo).
--   DELETE: through leave_duo() only, so partners' active duo falls back.
--   SELECT: non-members can't see duos blocked with any of their duos.
-- ================================================================
drop policy if exists duo_insert on public.duo_profile;
drop policy if exists duo_delete_members on public.duo_profile;

revoke insert, update, delete on public.duo_profile from anon, authenticated;
grant  update (bio, photos, active_week) on public.duo_profile to authenticated;

drop policy if exists duo_update_members on public.duo_profile;
create policy duo_update_members on public.duo_profile
  for update using (public.is_duo_member(id))
  with check (public.is_duo_member(id));

drop policy if exists duo_read_active on public.duo_profile;
create policy duo_read_active on public.duo_profile
  for select using (
    public.is_duo_member(id)
    or (status = 'active' and not public.blocked_with_me(id))
  );


-- ================================================================
-- 3. duo_invite
--   0005 let any user read every PENDING invite and retarget/accept any of
--   them (WITH CHECK couldn't stop rewriting created_duo_id). Now:
--     SELECT  creator or accepter only
--     INSERT  as yourself, pending, unaccepted
--     UPDATE  creator may cancel their own pending invite (status only)
--     ACCEPT  accept_duo_invite(code) — validates the code server-side,
--             creates the duo, links the invite, sets active duo.
-- ================================================================
drop policy if exists duo_invite_read on public.duo_invite;
create policy duo_invite_read on public.duo_invite
  for select using (
    creator_user_id = auth.uid() or accepted_by_user_id = auth.uid()
  );

drop policy if exists duo_invite_insert on public.duo_invite;
create policy duo_invite_insert on public.duo_invite
  for insert with check (
    creator_user_id = auth.uid()
    and status = 'pending'
    and accepted_by_user_id is null
    and created_duo_id is null
  );

revoke update on public.duo_invite from anon, authenticated;
grant  update (status) on public.duo_invite to authenticated;

drop policy if exists duo_invite_update on public.duo_invite;
create policy duo_invite_update on public.duo_invite
  for update
  using (creator_user_id = auth.uid() and status = 'pending')
  with check (creator_user_id = auth.uid() and status = 'cancelled');

-- accept_duo_invite : redeem a code. Raises machine-readable tokens:
--   'code_not_found' | 'not_pending' | 'expired' | 'own_invite' | 'already_paired'
-- Returns the new duo_profile row. The accepter's active duo is set to it;
-- the creator's too if they have none yet (confirmInviteAccepted still works).
create or replace function public.accept_duo_invite(p_code text)
returns public.duo_profile
language plpgsql
security definer
set search_path = public
as $$
declare
  v_inv public.duo_invite;
  v_duo public.duo_profile;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select * into v_inv
  from public.duo_invite
  where code = upper(btrim(coalesce(p_code, '')))
  for update;

  if v_inv.id is null then
    raise exception 'code_not_found' using errcode = 'P0002';
  end if;
  if v_inv.status <> 'pending' then
    raise exception 'not_pending' using errcode = '22023';
  end if;
  if v_inv.expires_at is not null and v_inv.expires_at < now() then
    raise exception 'expired' using errcode = '22023';
  end if;
  if v_inv.creator_user_id = auth.uid() then
    raise exception 'own_invite' using errcode = '22023';
  end if;

  begin
    insert into public.duo_profile (member_a, member_b)
    values (v_inv.creator_user_id, auth.uid())
    returning * into v_duo;
  exception when unique_violation then
    raise exception 'already_paired' using errcode = '23505';
  end;

  update public.duo_invite
     set status = 'accepted',
         accepted_by_user_id = auth.uid(),
         created_duo_id = v_duo.id
   where id = v_inv.id;

  update public.app_user set active_duo_id = v_duo.id where id = auth.uid();
  update public.app_user set active_duo_id = v_duo.id
   where id = v_inv.creator_user_id and active_duo_id is null;

  return v_duo;
end;
$$;

revoke execute on function public.accept_duo_invite(text) from anon, public;
grant  execute on function public.accept_duo_invite(text) to authenticated;


-- ================================================================
-- 1. match — clients may only cancel an active match (the app does this
-- right after blocking, ReportBlockService.blockMatch). 0002's policy had
-- no WITH CHECK, so a member could repoint duo_a/duo_b at any duo, revive
-- a cancelled match, or write meetup_* directly (bypassing set_meetup_spot).
-- Only `status` is column-granted; the row must be active before and
-- cancelled after. A repeat cancel of an already-cancelled match (e.g. the
-- block trigger below got there first) matches 0 rows: a no-op, not an error.
-- ================================================================
revoke insert, update, delete on public.match from anon, authenticated;
grant  update (status) on public.match to authenticated;

drop policy if exists match_update on public.match;
create policy match_update on public.match
  for update
  using (
    status = 'active'
    and (public.is_duo_member(duo_a) or public.is_duo_member(duo_b))
  )
  with check (
    status = 'cancelled'
    and (public.is_duo_member(duo_a) or public.is_duo_member(duo_b))
  );


-- ================================================================
-- 4. Storage — other duos' photos must be signable for browse / pending
-- tray / matches. 0006 kept reads members-only. Add a read policy for
-- ACTIVE duos not blocked with any of the caller's duos. Writes stay
-- members-only (0006 policies unchanged).
-- ================================================================
create or replace function public.can_view_duo_folder(p_folder text)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  return public.can_view_duo(p_folder::uuid);
exception when invalid_text_representation then
  return false;  -- folder name isn't a duo id
end;
$$;

revoke execute on function public.can_view_duo_folder(text) from anon, public;
grant  execute on function public.can_view_duo_folder(text) to authenticated;

drop policy if exists duo_photos_read_viewable on storage.objects;
create policy duo_photos_read_viewable on storage.objects
  for select to authenticated using (
    bucket_id = 'duo-photos'
    and public.can_view_duo_folder( (storage.foldername(name))[1] )
  );


-- ================================================================
-- 5. block — server-side enforcement.
--   * reads of blocked duos: duo_read_active above (both directions,
--     relative to ANY of my duos)
--   * likes across a block: like_intent_insert below
--   * duo_like / match across a block: 0004 triggers redefined below
--   * creating a block cancels any active match between the two duos and
--     drops pending likes between them
--   * block rows: insert / delete by the blocker's members; no UPDATE
--     (0002's FOR ALL let a blocker repoint a block row)
-- ================================================================
drop policy if exists block_write on public.block;
drop policy if exists block_insert on public.block;
create policy block_insert on public.block
  for insert with check (
    public.is_duo_member(blocker_duo_id) and blocker_duo_id <> blocked_duo_id
  );
drop policy if exists block_delete on public.block;
create policy block_delete on public.block
  for delete using (public.is_duo_member(blocker_duo_id));

create or replace function public.on_block_created()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  perform pg_advisory_xact_lock(public.duo_pair_lock_key(new.blocker_duo_id, new.blocked_duo_id));

  update public.match
     set status = 'cancelled'
   where status = 'active'
     and ((duo_a = new.blocker_duo_id and duo_b = new.blocked_duo_id)
       or (duo_a = new.blocked_duo_id and duo_b = new.blocker_duo_id));

  delete from public.like_intent
   where (from_duo_id = new.blocker_duo_id and target_duo_id = new.blocked_duo_id)
      or (from_duo_id = new.blocked_duo_id and target_duo_id = new.blocker_duo_id);

  delete from public.duo_like
   where (from_duo_id = new.blocker_duo_id and to_duo_id = new.blocked_duo_id)
      or (from_duo_id = new.blocked_duo_id and to_duo_id = new.blocker_duo_id);

  return new;
end;
$$;

drop trigger if exists trg_on_block_created on public.block;
create trigger trg_on_block_created
  after insert on public.block
  for each row execute function public.on_block_created();


-- ================================================================
-- 6. like_intent — validate the target server-side.
-- Reject: target = from, a target the actor is also a member of, a
-- non-active target (or from-duo), and anything across a block.
-- ================================================================
create or replace function public.can_like(p_from uuid, p_target uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select p_from <> p_target
    and exists (select 1 from public.duo_profile f
                where f.id = p_from and f.status = 'active'
                  and (f.member_a = auth.uid() or f.member_b = auth.uid()))
    and exists (select 1 from public.duo_profile t
                where t.id = p_target and t.status = 'active'
                  and t.member_a <> auth.uid() and t.member_b <> auth.uid())
    and not public.is_blocked_between(p_from, p_target);
$$;

revoke execute on function public.can_like(uuid, uuid) from anon, public;
grant  execute on function public.can_like(uuid, uuid) to authenticated;

revoke update on public.like_intent from anon, authenticated;

drop policy if exists like_intent_insert on public.like_intent;
create policy like_intent_insert on public.like_intent
  for insert with check (
    actor_user_id = auth.uid()
    and public.can_like(from_duo_id, target_duo_id)
  );


-- ================================================================
-- 7. chat_message — only into an ACTIVE match (a cancelled match, e.g.
-- after a block, is read-only history).
-- ================================================================
create or replace function public.is_active_match_participant(p_match_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select public.is_match_participant(p_match_id)
     and exists (select 1 from public.match m
                 where m.id = p_match_id and m.status = 'active');
$$;

revoke execute on function public.is_active_match_participant(uuid) from anon, public;
grant  execute on function public.is_active_match_participant(uuid) to authenticated;

revoke update, delete on public.chat_message from anon, authenticated;

drop policy if exists chat_insert on public.chat_message;
create policy chat_insert on public.chat_message
  for insert with check (
    sender_user_id = auth.uid()
    and public.is_active_match_participant(match_id)
  );


-- ================================================================
-- 8. report — moderation evidence must survive leave_duo (deletes the
-- duo -> cascaded the report away) and account deletion (deletes app_user).
-- FKs become ON DELETE SET NULL; reporter/target become nullable. New
-- reports must still name a target.
-- ================================================================
do $$
declare
  r record;
begin
  for r in
    select con.conname
    from pg_constraint con
    join pg_attribute att
      on att.attrelid = con.conrelid and att.attnum = any (con.conkey)
    where con.conrelid = 'public.report'::regclass
      and con.contype = 'f'
      and att.attname in ('reporter_user_id', 'target_duo_id', 'match_id')
  loop
    execute format('alter table public.report drop constraint %I', r.conname);
  end loop;
end $$;

alter table public.report alter column reporter_user_id drop not null;
alter table public.report alter column target_duo_id    drop not null;

alter table public.report
  add constraint report_reporter_user_id_fkey
    foreign key (reporter_user_id) references public.app_user (id) on delete set null,
  add constraint report_target_duo_id_fkey
    foreign key (target_duo_id) references public.duo_profile (id) on delete set null,
  add constraint report_match_id_fkey
    foreign key (match_id) references public.match (id) on delete set null;

drop policy if exists report_insert on public.report;
create policy report_insert on public.report
  for insert with check (
    reporter_user_id = auth.uid() and target_duo_id is not null
  );


-- ================================================================
-- 9 + 10 + 5. Matching engine (redefines 0004's two trigger functions).
--
--  * Race (10): both functions take a transaction-scoped advisory lock on
--    the unordered duo pair first, so two members tapping at once (or both
--    duos completing at once) serialize and the second sees the first's
--    rows — no lost duo_like / match.
--  * Blocks (5): no duo_like or match across a block.
--  * Rematch (9): duo_like rows used to persist and the match trigger only
--    fires on a NEW duo_like insert, so a pair could never match again.
--    Now, once a pair is mutual, its like_intent + duo_like rows (both
--    directions) are consumed — whether a match was created or the 7-day
--    guard refused one — so the pair can like each other afresh later.
--    The 7-day guard itself is unchanged.
-- ================================================================
create or replace function public.promote_like_intent()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  m_a uuid;
  m_b uuid;
  both_agreed boolean;
begin
  perform pg_advisory_xact_lock(public.duo_pair_lock_key(new.from_duo_id, new.target_duo_id));

  if public.is_blocked_between(new.from_duo_id, new.target_duo_id) then
    return new;
  end if;

  select member_a, member_b into m_a, m_b
  from public.duo_profile
  where id = new.from_duo_id;

  select
    exists(select 1 from public.like_intent
           where from_duo_id = new.from_duo_id
             and target_duo_id = new.target_duo_id
             and actor_user_id = m_a)
    and
    exists(select 1 from public.like_intent
           where from_duo_id = new.from_duo_id
             and target_duo_id = new.target_duo_id
             and actor_user_id = m_b)
  into both_agreed;

  if both_agreed then
    insert into public.duo_like (from_duo_id, to_duo_id)
    values (new.from_duo_id, new.target_duo_id)
    on conflict (from_duo_id, to_duo_id) do nothing;
  end if;

  return new;
end;
$$;

create or replace function public.create_match_on_mutual_like()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  reverse_exists boolean;
  recent_match   boolean;
begin
  perform pg_advisory_xact_lock(public.duo_pair_lock_key(new.from_duo_id, new.to_duo_id));

  if public.is_blocked_between(new.from_duo_id, new.to_duo_id) then
    return new;
  end if;

  select exists(
    select 1 from public.duo_like
    where from_duo_id = new.to_duo_id
      and to_duo_id   = new.from_duo_id
  ) into reverse_exists;

  if not reverse_exists then
    return new;
  end if;

  -- avoid rematch within 7 days (either ordering)
  select exists(
    select 1 from public.match
    where created_at > now() - interval '7 days'
      and (
        (duo_a = new.from_duo_id and duo_b = new.to_duo_id) or
        (duo_a = new.to_duo_id   and duo_b = new.from_duo_id)
      )
  ) into recent_match;

  if not recent_match then
    insert into public.match (duo_a, duo_b, status)
    values (new.from_duo_id, new.to_duo_id, 'active');
  end if;

  -- Consume the pair's likes (both directions) so a later rematch can form.
  delete from public.like_intent
   where (from_duo_id = new.from_duo_id and target_duo_id = new.to_duo_id)
      or (from_duo_id = new.to_duo_id   and target_duo_id = new.from_duo_id);

  delete from public.duo_like
   where (from_duo_id = new.from_duo_id and to_duo_id = new.to_duo_id)
      or (from_duo_id = new.to_duo_id   and to_duo_id = new.from_duo_id);

  return new;
end;
$$;

-- duo_like is trigger-written only.
revoke insert, update, delete on public.duo_like from anon, authenticated;
