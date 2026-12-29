-- ============================================================
-- Roomeet — 0008_fix_edu_hook_email.sql
-- Fix: the before-user-created hook (0003) read the email from
-- user_metadata / claims / top level, but Supabase Auth sends it at
-- event.user.email. Every signup fell through to "No email on signup
-- request." and was rejected — .edu included.
--
-- Same function, same rule (any *.edu); only the email lookup changes.
-- The old paths stay as fallbacks.
-- ============================================================

create or replace function public.hook_restrict_signup_to_edu(event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  user_email text;
  domain     text;
begin
  user_email := lower(coalesce(
    event -> 'user' ->> 'email',            -- before-user-created payload
    event -> 'user_metadata' ->> 'email',
    event -> 'claims' ->> 'email',
    event ->> 'email'
  ));

  if user_email is null then
    return jsonb_build_object(
      'error', jsonb_build_object(
        'http_code', 400,
        'message', 'No email on signup request.'
      )
    );
  end if;

  domain := split_part(user_email, '@', 2);

  -- RULE: allow any *.edu address.
  if domain like '%.edu' then
    return event;  -- allow
  end if;

  return jsonb_build_object(
    'error', jsonb_build_object(
      'http_code', 403,
      'message', 'Roomeet is for verified .edu student emails only.'
    )
  );
end;
$$;

grant execute on function public.hook_restrict_signup_to_edu(jsonb)
  to supabase_auth_admin;
revoke execute on function public.hook_restrict_signup_to_edu(jsonb)
  from authenticated, anon, public;
