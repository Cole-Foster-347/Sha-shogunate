"""Shared helpers for the Roomeet backend test suite.

Pure Python 3 stdlib. Talks to Supabase exactly like the app does: the anon
key plus a user JWT (PostgREST + RLS, Auth, Storage). The service-role key is
never used or required.

Config (never printed):
  SUPABASE_URL / SUPABASE_ANON_KEY env vars, else parsed from
  oneshot/oneshot/Config/Environment.swift (relative to the repo root).

Test accounts: every run signs up fresh users named
  ci-<run-id>-<n>@roomeet-test.edu
with a random run id, so each run starts from a clean state and never touches
the manual test1..test24@roomeet-test.edu accounts. Users are deleted at the
end of the run via the delete_my_account() RPC (best effort). A crashed or
interrupted run leaves throwaway users behind — there is no service-role key
to clean those up, which is acceptable on the dev project. Set
ROOMEET_TEST_KEEP=1 to skip cleanup when debugging.
"""
import json
import os
import re
import secrets
import sys
import threading
import time
import traceback
import urllib.error
import urllib.request
import uuid

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
ENV_SWIFT = os.path.join(REPO_ROOT, "oneshot", "oneshot", "Config", "Environment.swift")

# Test-only password for throwaway ci-* accounts on the dev project.
PASSWORD = "RoomeetCiTest123!"
EMAIL_DOMAIN = "roomeet-test.edu"
RUN_ID = secrets.token_hex(4)
TIMEOUT = 30
OK = (200, 201, 204)


# ----------------------------------------------------------------- config
def _load_config():
    url = os.environ.get("SUPABASE_URL")
    key = os.environ.get("SUPABASE_ANON_KEY")
    if not (url and key):
        try:
            src = open(ENV_SWIFT).read()
        except OSError:
            sys.exit(f"config: set SUPABASE_URL and SUPABASE_ANON_KEY, or create {ENV_SWIFT}")
        mu = re.search(r'supabaseURL\s*=\s*"([^"]+)"', src)
        mk = re.search(r'supabaseAnonKey\s*=\s*"([^"]+)"', src)
        if not (mu and mk) or "YOUR_" in mu.group(1) + mk.group(1):
            sys.exit(f"config: supabaseURL / supabaseAnonKey not found in {ENV_SWIFT}")
        url, key = url or mu.group(1), key or mk.group(1)
    return url.rstrip("/"), key


URL, KEY = _load_config()


def project_ref():
    m = re.match(r"https://([a-z0-9]+)\.supabase\.co", URL)
    return m.group(1) if m else URL


# ------------------------------------------------------------------- http
def req(method, path, token=None, body=None, prefer=None, raw=None, ctype="application/json"):
    """Returns (status, parsed_json_or_text). Never raises on HTTP errors."""
    h = {"apikey": KEY, "Content-Type": ctype}
    if token:
        h["Authorization"] = "Bearer " + token
    if prefer:
        h["Prefer"] = prefer
    data = raw if raw is not None else (json.dumps(body).encode() if body is not None else None)
    r = urllib.request.Request(URL + path, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(r, timeout=TIMEOUT) as resp:
            status, text = resp.status, resp.read().decode(errors="replace")
    except urllib.error.HTTPError as e:
        status, text = e.code, e.read().decode(errors="replace")
    try:
        return status, (json.loads(text) if text else None)
    except ValueError:
        return status, text


# ---------------------------------------------------------------- results
class Suite:
    """Collects PASS/FAIL per check for one suite."""

    def __init__(self, name):
        self.name = name
        self.results = []
        self.photos = []     # (user, storage path) to delete before cleanup

    def check(self, name, ok, ev=""):
        ok = bool(ok)
        self.results.append((name, ok))
        line = f"{'PASS' if ok else 'FAIL'}  [{self.name}] {name}"
        if not ok and ev != "":
            line += "  | " + str(ev)[:300]
        print(line, flush=True)
        return ok

    @property
    def passed(self):
        return sum(1 for _, ok in self.results if ok)

    @property
    def failed(self):
        return [n for n, ok in self.results if not ok]

    def execute(self, body):
        """Run body(self); a fixture error becomes a FAIL check. Always cleans up."""
        try:
            body(self)
        except Exception as e:  # noqa: BLE001
            tb = traceback.extract_tb(e.__traceback__)[-1]
            self.check(f"suite aborted: {type(e).__name__}: {e} "
                       f"({os.path.basename(tb.filename)}:{tb.lineno})", False)
        finally:
            self.cleanup()
        return self

    # ------------------------------------------------------- fixtures
    def new_users(self, count):
        """`count` users with no duos, from the shared per-run pool."""
        return POOL.get(count)

    def cleanup(self):
        """Per-suite cleanup: uploaded photos. Users are deleted by POOL.cleanup()."""
        for u, path in self.photos:
            req("DELETE", "/storage/v1/object/duo-photos", u.token, {"prefixes": [path]})
        self.photos.clear()


def _parallel(fn, items):
    th = [threading.Thread(target=fn, args=(x,)) for x in items]
    [t.start() for t in th]
    [t.join() for t in th]


def leave_all_duos(u):
    s, duos = u.rpc("my_duos")
    for d in duos if s == 200 and isinstance(duos, list) else []:
        u.rpc("leave_duo", {"p_duo_id": d["id"]})


class Pool:
    """Users shared by all suites in one run. Supabase Auth rate-limits
    signups per IP (~30 / 5 min on the default config), so a full run signs up
    only as many users as the largest suite needs (plus replacements for any
    a test deletes) and resets them (leave every duo) between suites."""

    def __init__(self):
        self.users = []

    def get(self, count):
        alive = [u for u in self.users if u.alive]
        missing = count - len(alive)
        if missing > 0:
            base = len(self.users)
            out, errs = [None] * missing, []

            def one(i):
                n = base + i + 1
                try:
                    out[i] = User.signup(f"ci-{RUN_ID}-{n}@{EMAIL_DOMAIN}", f"CI{n}")
                except Exception as e:  # noqa: BLE001
                    errs.append(str(e))

            _parallel(one, range(missing))
            self.users.extend(u for u in out if u)
            if errs:
                raise RuntimeError("signup failed: " + errs[0])
            alive = [u for u in self.users if u.alive]
        chosen = alive[:count]
        _parallel(leave_all_duos, chosen)
        return chosen

    def cleanup(self):
        live = [u for u in self.users if u.alive]
        if os.environ.get("ROOMEET_TEST_KEEP") == "1":
            print(f"(ROOMEET_TEST_KEEP=1: leaving {len(live)} ci-{RUN_ID}-* users)")
            return
        leftovers = []

        def one(u):
            leave_all_duos(u)
            s, _ = u.rpc("delete_my_account")
            if s in OK:
                u.alive = False
            else:
                leftovers.append(u.email)

        _parallel(one, live)
        if leftovers:
            print(f"warning: could not delete {len(leftovers)} ci-{RUN_ID}-* test users (left on project)")


POOL = Pool()


class User:
    def __init__(self, email, token, uid, name):
        self.email, self.token, self.id, self.name = email, token, uid, name
        self.alive = True

    def __repr__(self):  # never expose the token
        return f"User({self.email})"

    @classmethod
    def signup(cls, email, name):
        s, d = req("POST", "/auth/v1/signup", body={"email": email, "password": PASSWORD})
        if s == 429:
            raise RuntimeError("auth rate limit hit (429) — wait a few minutes and rerun")
        tok = d.get("access_token") if isinstance(d, dict) else None
        if not tok:  # email confirmation on, or signup returned no session
            s, d = req("POST", "/auth/v1/token?grant_type=password",
                       body={"email": email, "password": PASSWORD})
            if s != 200:
                msg = d.get("msg") or d.get("error_description") or d.get("message") if isinstance(d, dict) else d
                raise RuntimeError(f"{email}: login failed ({s}: {msg})")
            tok = d["access_token"]
        u = cls(email, tok, d["user"]["id"], name)
        s, _ = req("PATCH", f"/rest/v1/app_user?id=eq.{u.id}", tok, {"name": name}, prefer="return=minimal")
        if s not in OK:
            raise RuntimeError(f"{email}: could not set name ({s})")
        return u

    # ------------------------------------------------------- shortcuts
    def rpc(self, fn, args=None):
        return req("POST", f"/rest/v1/rpc/{fn}", self.token, args or {})

    def get(self, path):
        return req("GET", "/rest/v1/" + path, self.token)

    def post(self, table, body, prefer="return=representation"):
        return req("POST", "/rest/v1/" + table, self.token, body, prefer=prefer)

    def patch(self, path, body, prefer="return=representation"):
        return req("PATCH", "/rest/v1/" + path, self.token, body, prefer=prefer)

    def delete(self, path, prefer="return=representation"):
        return req("DELETE", "/rest/v1/" + path, self.token, prefer=prefer)

    def like(self, from_duo, target_duo):
        return self.post("like_intent", {"from_duo_id": from_duo, "target_duo_id": target_duo,
                                         "actor_user_id": self.id}, prefer="return=minimal")


# ---------------------------------------------------------------- helpers
def invite_code():
    alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    return "".join(secrets.choice(alphabet) for _ in range(4)) + "-" + \
        "".join(secrets.choice(alphabet) for _ in range(4))


def make_duo(creator, partner):
    """creator inserts an invite, partner accepts via RPC (DuoInviteService path).
    Raises on failure (fixture, not a check). Returns the duo id."""
    code = invite_code()
    s, inv = creator.post("duo_invite", {"code": code, "creator_user_id": creator.id, "status": "pending"})
    if s not in OK:
        raise RuntimeError(f"make_duo: invite insert failed ({s}: {inv})")
    s, duo = partner.rpc("accept_duo_invite", {"p_code": code})
    if s != 200 or not isinstance(duo, dict) or not duo.get("id"):
        raise RuntimeError(f"make_duo: accept failed ({s}: {duo})")
    return duo["id"]


def set_active(user, duo):
    s, d = user.rpc("set_active_duo", {"p_duo_id": duo})
    if s not in OK:
        raise RuntimeError(f"set_active_duo failed ({s}: {d})")


def pair_filter(col_a, col_b, x, y):
    return f"or=(and({col_a}.eq.{x},{col_b}.eq.{y}),and({col_a}.eq.{y},{col_b}.eq.{x}))"


def matches_between(user, x, y, select="id,status"):
    s, d = user.get(f"match?select={select}&{pair_filter('duo_a', 'duo_b', x, y)}")
    return d if s == 200 and isinstance(d, list) else []


def mutual_match(a1, a2, A, b1, b2, B):
    """All four members like; returns the active match id (raises if none)."""
    for u, f, t in ((a1, A, B), (a2, A, B), (b1, B, A), (b2, B, A)):
        s, d = u.like(f, t)
        if s not in OK:
            raise RuntimeError(f"mutual_match: like failed ({s}: {d})")
    m = [r for r in matches_between(a1, A, B) if r["status"] == "active"]
    if len(m) != 1:
        raise RuntimeError(f"mutual_match: expected 1 active match, got {m}")
    return m[0]["id"]


def err_text(d):
    return json.dumps(d) if not isinstance(d, str) else d


def new_uuid():
    return str(uuid.uuid4())


def now():
    return time.monotonic()
