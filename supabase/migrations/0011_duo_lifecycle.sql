-- ============================================================
-- Roomeet — 0011_duo_lifecycle.sql
-- Multiple duos + active-duo switcher, leave duo, partner names.
--
--   my_duos()              -> my active duos + partner id/name (app_user is
--                             self-read only under RLS, so names come via
--                             this security-definer function, never email)
--   set_active_duo(id)     -> switch the identity I browse/match as (§2, §4.4)
--   leave_duo(id)          -> cancel the duo's matches, delete the duo, and
--                             re-point both members' active_duo_id (§2:
--                             "Cancel match; delete duo profile")
--   delete_my_account()    -> in-app account deletion
--
-- Also adds app_user to the Realtime publication so a partner's phone learns
-- immediately when a leave clears its active duo.
-- ============================================================

-- ----------------------------------------------------------------
-- my_duos : every ACTIVE duo the caller belongs to, with partner name.
-- ----------------------------------------------------------------
create or replace function public.my_duos()
returns table (
  id            uuid,
  member_a      uuid,
  member_b      uuid,
  photos        text[],
  bio           text,
  active_week   int,
  status        text,
  created_at    timestamptz,
  partner_id    uuid,
  partner_name  text
)
language sql
stable
security definer
set search_path = public
as $$
  select d.id, d.member_a, d.member_b, d.photos, d.bio, d.active_week,
         d.status, d.created_at,
         p.id   as partner_id,
         p.name as partner_name
  from public.duo_profile d
  join public.app_user p
    on p.id = case when d.member_a = auth.uid() then d.member_b else d.member_a end
  where d.status = 'active'
    and (d.member_a = auth.uid() or d.member_b = auth.uid())
  order by d.created_at asc;
$$;

revoke execute on function public.my_duos() from anon, public;
grant  execute on function public.my_duos() to authenticated;

-- ----------------------------------------------------------------
-- set_active_duo : only to an active duo you are a member of.
-- (The app_user self-update policy alone would let a client point
-- active_duo_id at someone else's duo.)
-- ----------------------------------------------------------------
create or replace function public.set_active_duo(p_duo_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  if not exists (
    select 1 from public.duo_profile d
    where d.id = p_duo_id
      and d.status = 'active'
      and (d.member_a = auth.uid() or d.member_b = auth.uid())
  ) then
    raise exception 'not a member of that duo' using errcode = '42501';
  end if;

  update public.app_user set active_duo_id = p_duo_id where id = auth.uid();
end;
$$;

revoke execute on function public.set_active_duo(uuid) from anon, public;
grant  execute on function public.set_active_duo(uuid) to authenticated;

-- ----------------------------------------------------------------
-- leave_duo : either member may end the duo (equal control, §2).
--   1. status -> 'cancelled'  (trg_cancel_matches cancels active matches)
--   2. each member whose active_duo_id was this duo falls back to their
--      most recent other active duo, or null (-> create/join screen)
--   3. delete the duo_profile (cascades intents, likes, matches, chat,
--      check-ins). Storage photos are removed by the client BEFORE calling
--      this, while Storage RLS still recognises it as a member.
-- Returns the deleted duo's photo paths for any client-side cleanup.
-- ----------------------------------------------------------------
create or replace function public.leave_duo(p_duo_id uuid)
returns text[]
language plpgsql
security definer
set search_path = public
as $$
declare
  v_a      uuid;
  v_b      uuid;
  v_photos text[];
  v_member uuid;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select member_a, member_b, photos into v_a, v_b, v_photos
  from public.duo_profile
  where id = p_duo_id
  for update;

  if not found or auth.uid() not in (v_a, v_b) then
    raise exception 'not a member of that duo' using errcode = '42501';
  end if;

  update public.duo_profile set status = 'cancelled' where id = p_duo_id;

  foreach v_member in array array[v_a, v_b] loop
    update public.app_user u
    set active_duo_id = (
      select d.id from public.duo_profile d
      where d.status = 'active'
        and d.id <> p_duo_id
        and (d.member_a = v_member or d.member_b = v_member)
      order by d.created_at desc
      limit 1
    )
    where u.id = v_member
      and u.active_duo_id = p_duo_id;
  end loop;

  delete from public.duo_profile where id = p_duo_id;

  return v_photos;
end;
$$;

revoke execute on function public.leave_duo(uuid) from anon, public;
grant  execute on function public.leave_duo(uuid) to authenticated;

-- ----------------------------------------------------------------
-- delete_my_account : in-app account deletion (App Store requirement).
-- Deleting auth.users cascades app_user -> duo_profile (member FKs)
-- -> intents, likes, matches, chat, check-ins. The client calls
-- leave_duo for each duo first so partners' active_duo_id falls back
-- and Storage photos are cleaned up while still permitted.
-- ----------------------------------------------------------------
create or replace function public.delete_my_account()
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  delete from auth.users where id = auth.uid();
end;
$$;

revoke execute on function public.delete_my_account() from anon, public;
grant  execute on function public.delete_my_account() to authenticated;

-- ----------------------------------------------------------------
-- Realtime: own app_user row (RLS app_user_self_read scopes delivery).
-- ----------------------------------------------------------------
do $$
begin
  alter publication supabase_realtime add table public.app_user;
exception when duplicate_object then null;
end $$;
