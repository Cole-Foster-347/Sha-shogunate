-- ============================================================
-- Roomeet — 0015_seed_interest_tags.sql
-- interest_tag is a curated, read-only vocabulary (0002: SELECT-only for
-- clients; writes need the table owner), but nothing ever populated it, so
-- the Edit Duo interests picker was empty. Seed a starter set. Idempotent:
-- re-running (or a tag added later by hand) is a no-op via the unique label.
-- ============================================================

insert into public.interest_tag (label) values
  ('Coffee'), ('Boba'), ('Brunch'), ('Late-night food'), ('Cooking'), ('Baking'),
  ('Board games'), ('Trivia'), ('Video games'), ('Anime'), ('Movies'), ('Reading'),
  ('Concerts'), ('Live music'), ('Karaoke'), ('Dancing'), ('Theater'), ('Comedy shows'),
  ('Museums'), ('Art'), ('Photography'), ('Thrifting'),
  ('Hiking'), ('Running'), ('Gym'), ('Climbing'), ('Basketball'), ('Soccer'), ('Pickleball'),
  ('Lake walks'), ('Biking'), ('Study sessions'), ('Startups'), ('Volunteering')
on conflict (label) do nothing;
