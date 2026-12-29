"""Two-code check-in lockout (0009 / 0010).

8 wrong codes lock that duo (per-duo counter) — even the correct code then
returns 'locked'. The other duo is unaffected. The 15-minute cooldown reset
is not exercised (it would need a 15-minute wait).
"""
from lib import Suite, make_duo, mutual_match, set_active

WRONG = "NOTAWORD"  # not in the server word list, so never the real code


def run():
    return Suite("checkin").execute(_run)


def _run(t):
    a1, a2, b1, b2 = t.new_users(4)
    A = make_duo(a1, a2)
    B = make_duo(b1, b2)
    set_active(a1, A)
    set_active(b1, B)
    M = mutual_match(a1, a2, A, b1, b2, B)

    s, r = a1.rpc("checkin_arrive", {"p_match_id": M, "p_code": WRONG})
    t.check("arrive before opening -> no_open_checkin", s >= 400 and "no_open_checkin" in str(r), (s, r))

    s, ci = a1.rpc("open_check_in", {"p_match_id": M})
    s2, ci2 = a1.rpc("open_check_in", {"p_match_id": M})
    t.check("open_check_in is idempotent", s == 200 and s2 == 200 and ci["id"] == ci2["id"], (ci, ci2))
    CID = ci["id"]
    _, ca = a1.get(f"check_in_code?select=code&check_in_id=eq.{CID}")
    _, cb = b1.get(f"check_in_code?select=code&check_in_id=eq.{CID}")
    code_a, code_b = ca[0]["code"], cb[0]["code"]

    results = [a1.rpc("checkin_arrive", {"p_match_id": M, "p_code": WRONG}) for _ in range(8)]
    t.check("8 wrong codes each return wrong_code",
            all(s == 200 and r["result"] == "wrong_code" for s, r in results), [r for _, r in results][-1])
    s, d = a2.get(f"check_in_code?select=failed_attempts,last_failed_at&check_in_id=eq.{CID}")
    t.check("failed_attempts counted per duo (8), visible to own duo", s == 200 and len(d) == 1
            and d[0]["failed_attempts"] == 8 and d[0]["last_failed_at"], d)

    s, r = a1.rpc("checkin_arrive", {"p_match_id": M, "p_code": code_b})
    t.check("9th attempt locked even with the correct code", s == 200 and r["result"] == "locked"
            and A not in r["check_in"]["arrived"], (s, r))
    s, r = a2.rpc("checkin_arrive", {"p_match_id": M, "p_code": code_b})
    t.check("partner in the same duo is also locked", s == 200 and r["result"] == "locked", (s, r))

    s, r = b1.rpc("checkin_arrive", {"p_match_id": M, "p_code": WRONG})
    t.check("other duo's wrong code -> wrong_code (not locked)", s == 200 and r["result"] == "wrong_code", (s, r))
    s, r = b1.rpc("checkin_arrive", {"p_match_id": M, "p_code": code_a})
    t.check("other duo unaffected: correct code -> ok, still open", s == 200 and r["result"] == "ok"
            and r["check_in"]["arrived"].get(B) is True and r["check_in"]["status"] == "open", (s, r))
    s, r = b2.rpc("checkin_arrive", {"p_match_id": M, "p_code": code_a})
    t.check("second arrival by same duo -> already_arrived", s == 200 and r["result"] == "already_arrived", (s, r))
    s, d = b2.get(f"check_in_code?select=failed_attempts&check_in_id=eq.{CID}")
    t.check("other duo's counter independent (1)", d and d[0]["failed_attempts"] == 1, d)

    s, r = a1.rpc("checkin_arrive", {"p_match_id": M, "p_code": code_b})
    s2, row = a1.get(f"check_in?select=status,arrived&id=eq.{CID}")
    t.check("locked duo still locked; check-in not complete", r.get("result") == "locked"
            and row[0]["status"] == "open" and row[0]["arrived"] == {B: True}, (r, row))

    a1.patch(f"match?id=eq.{M}", {"status": "cancelled"}, prefer="return=minimal")
    s, r = b1.rpc("checkin_arrive", {"p_match_id": M, "p_code": code_a})
    t.check("arrive on cancelled match -> match_inactive", s >= 400 and "match_inactive" in str(r), (s, r))
    s, r = b1.rpc("open_check_in", {"p_match_id": M})
    t.check("open_check_in on cancelled match -> match_inactive", s >= 400 and "match_inactive" in str(r), (s, r))
