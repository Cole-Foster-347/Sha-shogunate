-- ============================================================
-- Roomeet — 0014_duo_photos_bucket.sql
-- Create the PRIVATE `duo-photos` bucket from version control.
--
-- 0006 left bucket creation to the dashboard, and on roomeet-dev it was
-- never created: every upload / createSignedURL failed with "Bucket not
-- found", so 0006's and 0013's Storage policies had nothing to guard.
-- Inserting into storage.buckets is the supported way to do this in a
-- migration. Idempotent: an existing bucket (e.g. made in the dashboard)
-- is left as is.
--
-- public = false: objects are only reachable through signed, expiring
-- URLs (CLAUDE.md §4.7), authorized by the storage.objects policies in
-- 0006 (members write) and 0013 (viewers of active, non-blocked duos read).
-- ============================================================

insert into storage.buckets (id, name, public)
values ('duo-photos', 'duo-photos', false)
on conflict (id) do nothing;
