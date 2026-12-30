# Roomeet — CLAUDE.md
> Claude Code project context. Lives at repo root. Read on every session.
> iOS-only · Swift/SwiftUI · Supabase · MVP v1.1 · Owner: Cole

---

## 1. What Roomeet Is

An iOS app that pairs college friends into **duos** and gets two duos to meet IRL.
Loop: form a duo → browse other duos → **both members like** a duo → mutual likes create a match → **chat in-app** to coordinate (informal time) → optionally **check in** with a shared code.

**Tagline:** "Meet as a pair. 45 minutes. Zero pressure." · **Browse line:** "IRL > DMs"

---

## 2. Locked Architecture Decisions (do not relitigate)

| Decision | Choice |
|---|---|
| Platform | **iOS only**, Swift + SwiftUI, iOS 16+ (note: oneshot.xcodeproj currently sets deployment target 26.1) |
| Backend | **Supabase** (Postgres, Auth, Realtime, Storage) — no custom server |
| Existing Xcode code | **Overwrite** toward the architecture in this file (the app lives in the reused `oneshot/` project) |
| Duo control | **Equal** — member_a and member_b have identical rights |
| Likes | **Both members must like** a target (two-stage: intent → duo_like) |
| Partner sees | **Pending-likes tray**: "Your partner liked X — confirm or skip" |
| Multiple duos | **Allowed** — a user can be in many duos; one **active duo** at a time |
| Browse identity | **Active-duo switcher** — you browse/match as your active duo |
| Meetup time | **Informal, in chat** — no rigid confirm-both state machine |
| Chat | **In-app from day 1**, live via Supabase Realtime |
| Live updates | **Realtime** subscriptions (chat, match, check_in, like_intent) |
| Match on leave | **Cancel match; delete duo profile** (draft-save deferred) |
| Re-pairing | Either ex-member can form a new duo immediately |
| Auth | **Email + password** (Google sign-in wired but disabled until a client ID is set); **.edu enforced** by a before-user-created hook (0003, fixed in 0008) |
| Push (APNs) | **Stubbed module** — Apple Developer acct pending; wire up later |
| Moderation | **Trust + report/block** only |
| Penalty engine | **Deferred** behind penalty_engine flag (tables exist) |

---

## 3. Repo Layout

```
Sha-shogunate/
├── oneshot/                      # Xcode project oneshot.xcodeproj, scheme `oneshot`
│   └── oneshot/                  # app source (file-system synchronized groups:
│       │                         #   new files under here are built automatically)
│       ├── DuoDatingApp.swift    # RootView: splash → auth → duo setup → MainTabView
│       ├── oneshotApp.swift      # @main entry; AppState.swift = app-wide state
│       ├── Authentication/       # Welcome, Login, SignUp, ForgotPassword
│       ├── Duo/                  # duo setup (invite code), manage duos/switcher,
│       │                         #   Edit Duo, weekly reset sheet
│       ├── Browse/               # card stack, like, report
│       ├── PendingLikes/         # partner-liked tray (confirm/skip)
│       ├── Messaging/            # match list, live chat, meetup spot picker
│       ├── CheckIn/              # two-code check-in sheet (opened from chat)
│       ├── ThingsToDo/           # nearby spots (Apple Maps search, on-device)
│       ├── Settings/             # account: name, sign out, delete account
│       ├── Main/                 # MainTabView
│       ├── Services/             # one service per area (Auth, Duo, DuoInvite,
│       │                         #   Browse, Like, PendingLikes, Match, Chat,
│       │                         #   CheckIn, DuoPhoto, DuoEdit, ReportBlock,
│       │                         #   Places, Location), PushService (stub),
│       │                         #   Analytics (console stub); DTOs live here
│       ├── Shared/               # components, Copy.swift + Copy+*.swift
│       └── Config/               # SupabaseConfig (client), Environment.swift
│                                 #   (gitignored; copy Environment.swift.template)
├── supabase/
│   ├── migrations/               # 0001–0015 (source of truth, see §5)
│   └── tests/                    # DB tests (run via scripts/test-db.sh)
├── scripts/                      # test-all.sh, test-db.sh, test-ios.sh
├── SETUP.md                      # one-time setup, dev project, testing
├── HANDOFF.md                    # status / demo notes
└── CLAUDE.md
```

Migrations: 0001_init · 0002_rls · 0003_auth_edu_hook · 0004_triggers ·
0005_duo_invite · 0006_storage_photos · 0007_checkin · 0008_fix_edu_hook_email ·
0009_checkin_two_codes · 0010_checkin_lock_cooldown · 0011_duo_lifecycle ·
0012_meetup_spot · 0013_security_hardening · 0014_duo_photos_bucket ·
0015_seed_interest_tags

---

## 4. Hard Constraints (never violate)

1. **RLS always.** Only the authenticated Supabase client; never the service-role key on device.
2. **No GPS storage.** Check-in stores only arrived bool + timestamp.
3. **Both must like.** A like is never duo-level until both members tap it.
4. **Active-duo scoping.** Browse/like/match always run as app_user.active_duo_id.
5. **No age gate, no view caps, no paywall UI** in MVP.
6. **Secrets in env only** — never hardcode keys; load from xcconfig / env. Today that is the gitignored `oneshot/oneshot/Config/Environment.swift` (`AppEnvironment`; template: `Environment.swift.template`). The Supabase anon key is public by design — RLS is the protection.
7. **Signed, expiring URLs** for all Storage photos — never public URLs.
8. **Schema is owned by supabase/migrations/.** Generate Swift models to match; never invent columns.

---

## 5. Database — Source of Truth

The schema lives in supabase/migrations/. Key tables:

- app_user (id = auth uid, email, name, **active_duo_id**)
- duo_profile (member_a, member_b, photos[], bio, active_week, reliability_score, status)
- like_intent (from_duo_id, target_duo_id, **actor_user_id**) — one per member
- duo_like (from_duo_id, to_duo_id) — created by trigger when both members agree
- match (duo_a, duo_b, status: active|cancelled|completed)
- chat_message (match_id, sender_user_id, body, created_at)
- check_in (match_id, code, opened_at, window_secs, arrived jsonb, status) — `code` is legacy (NULL on new rows)
- check_in_code (0009) — one secret code **per duo** per check-in; each duo can read only its own; never on Realtime
- duo_invite (0005) — short invite code; redeemed via `accept_duo_invite(code)` RPC (0013), which creates the duo
- match meetup columns (0012) — meetup_name/address/lat/lng (a public venue, never a user's position), set via `set_meetup_spot` RPC
- report, block, penalty_event, credit, feature_flag, interests

**RPCs (security definer):** `my_duos`, `set_active_duo`, `leave_duo`, `delete_my_account` (0011) · `accept_duo_invite` (0013) · `open_check_in`, `checkin_arrive` (0009/0010) · `set_meetup_spot` (0012).

**Check-in flow (two codes, 0009/0010):** either duo opens a check-in from chat → each duo sees only its own code → you read yours aloud and enter theirs → `checkin_arrive` marks your duo arrived. Window is soft (default 600s). 8 wrong codes → 15-minute cooldown.

**Security hardening (0013):** clients can't insert duos (invite accept only) and may only move a match active → cancelled; duo members may update bio/photos/active_week only; app_user `name` only; blocks enforced server-side both ways (reads, likes, matches; a block ends the match); chat only into active matches; rematch allowed after 7 days because a mutual pair's likes are consumed.

**Storage (0006, 0014):** private `duo-photos` bucket (created by 0014), paths `<duo_id>/<uuid>.jpg`; members write, viewers of active non-blocked duos read; app uses signed URLs (1h).

**Matching flow (triggers, already written):**
like_intent insert → if both members agree → duo_like → if reverse duo_like exists and no match in last 7 days → match.

When generating Swift models, **match column names exactly** (snake_case → use CodingKeys).

---

## 6. Swift Conventions

- **SwiftUI + async/await + MVVM.** View + @StateObject ViewModel. No UIKit unless an SDK forces it. No Combine unless already present.
- **Supabase Swift SDK** for all DB/Auth/Realtime/Storage.
- **One Codable struct per table**, names matching DB (today these DTOs live beside their service in Services/; there is no Models/ folder).
- **No hardcoded user-facing strings** — put copy in Shared/Copy.swift.
- **Error handling:** throws / do-catch; never try!. Surface errors to a toast.
- **Photos:** compress to ≤ 1 MB JPEG before upload.
- **Active duo:** read/write app_user.active_duo_id; every browse/like query is scoped to it.

---

## 7. Build Order (each step builds on a working prior step)

1. **Supabase client + Auth** — email + password sign-in, session restore, .edu validated server-side. Verify a non-.edu email is rejected. (Email confirmation is OFF on the dev project pending a real email provider.)
2. **Models** — generate Codable structs for all tables.
3. **Duo create/join** — onboarding flow; set as active duo. Support multiple duos + switcher.
4. **Browse** — fetch active, non-blocked duos (exclude own duos); card stack; like_intent insert.
5. **Pending-likes tray** — show targets the partner liked but you haven't; confirm → insert your like_intent.
6. **Matches** — list active matches (Realtime).
7. **Chat** — per-match live chat (Realtime on chat_message).
8. **Check-in** — chat-triggered code; soft window; arrived sync.
9. **Profile/Settings** — edit duo, weekly reset prompt, report/block.
10. **Push (stub → real)** — PushService protocol with a no-op impl; swap to APNs once enrolled.

Do steps in order. After each, confirm it builds and the prior flow still works.

---

## 8. Realtime Patterns

Subscribe per-context, unsubscribe on view disappear:
- **Chat:** channel chat:<matchId>, listen to chat_message inserts where match_id = X.
- **Matches:** listen to match inserts/updates touching the active duo.
- **Check-in:** listen to check_in updates for the match.
- **Pending likes:** listen to like_intent inserts on the active duo's from_duo_id.

---

## 9. Copy Reference (use exactly)

| Context | Copy |
|---|---|
| Tagline | Meet as a pair. 45 minutes. Zero pressure. |
| Browse line | IRL > DMs |
| Like button | Like |
| Pending tray | Your partner liked this duo — you in? |
| Match toast | You matched — say hi? |
| Check-in prompt | Check in: read your code 'PINE' to your match, then enter theirs within 10 minutes. |
| Grace prompt | Your match checked in. Running late? You have 5 more minutes. |
| Weekly reset | New week — same wing or switching it up? |
| Leave duo confirm | Leaving ends this duo and its matches. Sure? |

---

## 10. PostHog Events (fire exactly)

onboard_complete · duo_created · active_duo_switched · profile_view ·
like_intent_sent · duo_like_formed · match_created · chat_message_sent ·
checkin_opened · checkin_success · report_sent · block_set

---

## 11. Out of Scope (do not build)

Calendar/slot scheduling · algorithmic/interest-weighted matching · admin console UI ·
automated no-show penalty cron (flag-gated) · solo "find me a wing" auto-matcher ·
sponsored spots / payments · premium paywall UI · ID/age verification · Android/web.

---

## 12. Pre-Merge Checklist

- [ ] Non-.edu signup is rejected by the hook
- [ ] Two test users complete: sign in → duo → browse → both-like → match → chat → check-in
- [ ] Multiple-duo switcher works; browse is correctly scoped to active duo
- [ ] Pending-likes tray promotes to a match only when both members like
- [ ] RLS verified with two sessions (user A cannot read user B's private rows)
- [ ] Photos via signed URLs (expiry ≤ 1h)
- [ ] git grep -iE "key|secret|token" returns no literals
- [ ] Realtime chat delivers live both directions
- [ ] 7-day rematch guard holds

---

## 13. Commands

\`\`\`bash
# Supabase (CLI via npx on this machine; dev project setup lives in SETUP.md)
npx supabase login
npx supabase link --project-ref <ref>
npx supabase db push                   # apply migrations/
npx supabase db reset                  # local: wipe + replay migrations

# iOS build check (needs oneshot/oneshot/Config/Environment.swift)
cd oneshot && xcodebuild -scheme oneshot \
  -destination 'generic/platform=iOS Simulator' build

# Tests
scripts/test-all.sh                    # both suites below; run before pushing
scripts/test-db.sh                     # supabase/tests/ (154 checks, ~50s; creates throwaway users)
scripts/test-ios.sh                    # oneshotTests (54 tests, on the "Roomeet Tests" simulator)
\`\`\`
