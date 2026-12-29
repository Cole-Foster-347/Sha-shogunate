"""Full user loop (CLAUDE.md §12 checklist item 2), mirroring the Swift services:
invite -> accept_duo_invite -> set_active_duo -> my_duos -> browse ->
both-must-like -> match -> chat -> set_meetup_spot -> two-code check-in ->
block -> delete_my_account.
"""
from lib import OK, PASSWORD, Suite, invite_code, matches_between, req


def run():
    return Suite("flow").execute(_run)


def _run(t):
    a1, a2, b1, b2 = t.new_users(4)
    t.check("4 fresh .edu users signed up with sessions", all(u.token and u.id for u in (a1, a2, b1, b2)))

    def form_duo(creator, partner):
        code = invite_code()
        s, inv = creator.post("duo_invite", {"code": code, "creator_user_id": creator.id, "status": "pending"})
        t.check(f"{creator.name} creates invite", s in OK and inv and inv[0]["code"] == code
                and inv[0]["status"] == "pending", (s, inv))
        # Partner types it lowercased with trailing space: RPC normalises.
        s, duo = partner.rpc("accept_duo_invite", {"p_code": code.lower() + " "})
        t.check(f"{partner.name} accepts via accept_duo_invite (normalised code)",
                s == 200 and isinstance(duo, dict) and duo.get("member_a") == creator.id
                and duo.get("member_b") == partner.id and duo.get("status") == "active", (s, duo))
        s, inv = creator.get(f"duo_invite?select=status,created_duo_id,accepted_by_user_id&code=eq.{code}")
        t.check(f"{creator.name} sees invite accepted with created_duo_id",
                s == 200 and inv and inv[0]["status"] == "accepted" and inv[0]["created_duo_id"] == duo["id"]
                and inv[0]["accepted_by_user_id"] == partner.id, (s, inv))
        s, r = creator.rpc("set_active_duo", {"p_duo_id": duo["id"]})
        s2, me = creator.get(f"app_user?select=active_duo_id&id=eq.{creator.id}")
        t.check(f"{creator.name} set_active_duo persists", s in OK and me and me[0]["active_duo_id"] == duo["id"],
                (s, r, me))
        return duo["id"]

    A = form_duo(a1, a2)
    B = form_duo(b1, b2)

    s, d = a2.get(f"app_user?select=active_duo_id&id=eq.{a2.id}")
    t.check("accepter's active duo set server-side", s == 200 and d and d[0]["active_duo_id"] == A, d)

    s, d = a1.rpc("my_duos")
    t.check("my_duos returns duo + partner name", s == 200 and isinstance(d, list)
            and any(r["id"] == A and r["partner_name"] == a2.name for r in d), (s, d))

    # RLS: app_user rows are self-only.
    s, d = a1.get(f"app_user?select=id,email&id=eq.{b1.id}")
    t.check("RLS: cannot read another user's app_user row", s == 200 and d == [], (s, d))
    s, d = a1.get("app_user?select=id")
    t.check("RLS: app_user listing returns only self", s == 200 and [r["id"] for r in d] == [a1.id], (s, d))

    # Browse visibility
    s, d = a1.get(f"duo_profile?select=id,member_a,member_b,status&id=eq.{B}")
    t.check("A can see B's active duo in browse", s == 200 and len(d) == 1 and d[0]["status"] == "active", (s, d))

    # Both-must-like
    def active_match():
        return [m for m in matches_between(a1, A, B) if m["status"] == "active"]

    s, _ = a1.like(A, B)
    t.check("first member like_intent accepted", s in OK, s)
    s, li = a2.get(f"like_intent?select=actor_user_id&from_duo_id=eq.{A}&target_duo_id=eq.{B}")
    t.check("partner sees the pending like (tray source)", s == 200 and [r["actor_user_id"] for r in li] == [a1.id],
            (s, li))
    s, dl = a1.get(f"duo_like?select=id&from_duo_id=eq.{A}&to_duo_id=eq.{B}")
    t.check("one member's like is not a duo_like", s == 200 and dl == [], dl)
    t.check("no match after one member likes", active_match() == [])
    a2.like(A, B)
    s, dl = a1.get(f"duo_like?select=id&from_duo_id=eq.{A}&to_duo_id=eq.{B}")
    t.check("both members like -> duo_like formed", s == 200 and len(dl) == 1, dl)
    b1.like(B, A)
    t.check("no match before the 4th like", active_match() == [])
    b2.like(B, A)
    m = active_match()
    t.check("match created once both members of both duos like", len(m) == 1, m)
    if not m:
        return
    M = m[0]["id"]
    s, d = b2.get(f"match?select=id&id=eq.{M}")
    t.check("other duo's member sees the match", s == 200 and len(d) == 1, d)

    # Chat
    s, d = a1.post("chat_message", {"match_id": M, "sender_user_id": a1.id, "body": "hi from A"})
    t.check("A sends chat", s in OK and d and d[0]["body"] == "hi from A", (s, d))
    s, d = b1.post("chat_message", {"match_id": M, "sender_user_id": b1.id, "body": "hi back"})
    t.check("B replies", s in OK and d and d[0]["sender_user_id"] == b1.id, (s, d))
    s, d = b2.get(f"chat_message?select=body,sender_user_id&match_id=eq.{M}&order=created_at")
    t.check("both directions readable by all 4 members", s == 200 and [r["body"] for r in d] == ["hi from A", "hi back"],
            (s, d))
    s, d = b1.post("chat_message", {"match_id": M, "sender_user_id": a1.id, "body": "spoof"})
    t.check("cannot send chat as another user", s >= 400, (s, d))

    # Meetup spot
    s, r = b1.rpc("set_meetup_spot", {"p_match_id": M, "p_name": "Plein Air Cafe",
                                      "p_address": "5751 S Woodlawn Ave", "p_lat": 41.789, "p_lng": -87.596})
    s2, d = a1.get(f"match?select=meetup_name,meetup_address,meetup_set_by&id=eq.{M}")
    t.check("set_meetup_spot visible to other duo", s in OK and d and d[0]["meetup_name"] == "Plein Air Cafe"
            and d[0]["meetup_set_by"] == b1.id, (s, r, d))

    # Two-code check-in
    s, c1 = a1.rpc("open_check_in", {"p_match_id": M})
    s2, c2 = b1.rpc("open_check_in", {"p_match_id": M})
    t.check("both sides open the same check-in (code not on row)",
            s == 200 and s2 == 200 and c1["id"] == c2["id"] and c1["code"] is None and c1["status"] == "open",
            (s, c1, s2, c2))
    CID = c1["id"]
    _, ca = a1.get(f"check_in_code?select=code,duo_id&check_in_id=eq.{CID}")
    _, cb = b2.get(f"check_in_code?select=code,duo_id&check_in_id=eq.{CID}")
    t.check("each side sees only its own code", len(ca) == 1 and len(cb) == 1 and ca[0]["duo_id"] == A
            and cb[0]["duo_id"] == B and ca[0]["code"] != cb[0]["code"], (ca, cb))
    s, r = a1.rpc("checkin_arrive", {"p_match_id": M, "p_code": ca[0]["code"]})
    t.check("own code rejected (wrong_code)", s == 200 and r["result"] == "wrong_code", (s, r))
    s, r = a2.rpc("checkin_arrive", {"p_match_id": M, "p_code": " " + cb[0]["code"].lower()})
    t.check("A enters B's code -> ok, still open", s == 200 and r["result"] == "ok"
            and r["check_in"]["status"] == "open" and r["check_in"]["arrived"].get(A) is True, (s, r))
    s, r = b2.rpc("checkin_arrive", {"p_match_id": M, "p_code": ca[0]["code"]})
    t.check("B enters A's code -> complete", s == 200 and r["result"] == "ok"
            and r["check_in"]["status"] == "complete", (s, r))
    s, r = a1.rpc("open_check_in", {"p_match_id": M})
    t.check("reopen returns the completed check-in", s == 200 and r["status"] == "complete" and r["id"] == CID, (s, r))
    s, d = b1.get(f"check_in?select=arrived,status&id=eq.{CID}")
    t.check("check_in stores only arrived flags + status", s == 200 and d and d[0]["arrived"] == {A: True, B: True},
            (s, d))

    # Block (ReportBlockService: insert block, then cancel match)
    s, d = b1.post("block", {"blocker_duo_id": B, "blocked_duo_id": A})
    t.check("B blocks A", s in OK, (s, d))
    b1.patch(f"match?id=eq.{M}", {"status": "cancelled"}, prefer="return=minimal")
    s, d = a1.get(f"match?select=status&id=eq.{M}")
    t.check("match cancelled", s == 200 and d and d[0]["status"] == "cancelled", d)
    s, d = a1.get(f"duo_profile?select=id&id=eq.{B}")
    t.check("A can no longer see B", s == 200 and d == [], d)
    s, d = a1.post("chat_message", {"match_id": M, "sender_user_id": a1.id, "body": "still there?"})
    t.check("chat refused on cancelled match", s >= 400, (s, d))

    # Leave duo: partner's active duo falls back, duo gone.
    s, r = a2.rpc("leave_duo", {"p_duo_id": A})
    s2, d = a1.get(f"duo_profile?select=id&id=eq.{A}")
    s3, me = a1.get(f"app_user?select=active_duo_id&id=eq.{a1.id}")
    t.check("leave_duo deletes duo and clears partner's active duo", s == 200 and d == []
            and me and me[0]["active_duo_id"] is None, (s, r, d, me))

    # Account deletion
    s, r = a1.rpc("delete_my_account")
    s2, d = req("POST", "/auth/v1/token?grant_type=password", body={"email": a1.email, "password": PASSWORD})
    t.check("delete_my_account removes the auth user", s in OK and s2 == 400, (s, r, s2))
    if s in OK:
        a1.alive = False
