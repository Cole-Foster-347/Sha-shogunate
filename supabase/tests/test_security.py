"""Security / RLS exploit checks (migrations 0003, 0005, 0006/0014, 0011, 0013).

Every exploit must FAIL (4xx, 0 rows affected, or state unchanged); every
legitimate path must still succeed. Section numbers refer to the threat list in
0013_security_hardening.sql.
"""
from lib import (OK, PASSWORD, RUN_ID, Suite, invite_code, make_duo, matches_between, new_uuid, pair_filter,
                 req, set_active)


def denied(s, d):
    """PostgREST write blocked: an error status, or zero rows affected."""
    return s >= 400 or d == []


def run():
    return Suite("security").execute(_run)


def _run(t):
    # ================= 0003/0008: .edu-only signup =================
    s, d = req("POST", "/auth/v1/signup", body={"email": f"ci-{RUN_ID}-nonedu@example.com", "password": PASSWORD})
    t.check("auth hook: non-.edu signup rejected", s >= 400 and not (isinstance(d, dict) and d.get("access_token")),
            (s, d))
    s, d = req("POST", "/auth/v1/signup", body={"email": f"ci-{RUN_ID}-sneaky@example.edu.com", "password": PASSWORD})
    t.check("auth hook: '.edu.com' lookalike rejected", s >= 400 and not (isinstance(d, dict) and d.get("access_token")),
            (s, d))

    u = t.new_users(8)
    u11, u12, u13, u14, u15, u16, u17, u18 = u

    # ================= 3. invites =================
    code1 = invite_code()
    s, inv = u11.post("duo_invite", {"code": code1, "creator_user_id": u11.id, "status": "pending"})
    t.check("invite create (creator)", s in OK and inv and inv[0]["code"] == code1, (s, inv))
    s, d = u13.get(f"duo_invite?select=*&code=eq.{code1}")
    t.check("3: non-creator cannot read pending invite by code", s == 200 and d == [], d)
    s, d = u13.get("duo_invite?select=id&status=eq.pending")
    t.check("3: non-creator cannot enumerate pending invites", s == 200 and d == [], f"{len(d)} rows")
    s, d = u13.patch(f"duo_invite?code=eq.{code1}", {"status": "accepted", "accepted_by_user_id": u13.id})
    t.check("3: non-creator cannot accept via PATCH", denied(s, d), (s, d))
    s, d = u13.post("duo_invite", {"code": invite_code(), "creator_user_id": u11.id, "status": "pending"})
    t.check("3: cannot create invite as someone else", s >= 400, (s, d))
    s, d = u11.rpc("accept_duo_invite", {"p_code": code1})
    t.check("3: cannot accept own invite", s >= 400 and "own_invite" in str(d), d)
    s, d = u13.rpc("accept_duo_invite", {"p_code": "NOPE-0000"})
    t.check("3: bad code rejected", s >= 400 and "code_not_found" in str(d), d)
    s, duoP = u12.rpc("accept_duo_invite", {"p_code": code1.lower()})
    t.check("invite accept RPC forms duo", s == 200 and duoP.get("member_a") == u11.id
            and duoP.get("member_b") == u12.id, (s, duoP))
    P = duoP["id"]
    s, d = u13.rpc("accept_duo_invite", {"p_code": code1})
    t.check("3: accepted invite cannot be re-accepted", s >= 400 and "not_pending" in str(d), d)
    s, d = u11.get(f"duo_invite?select=status,created_duo_id&code=eq.{code1}")
    t.check("creator sees accepted invite", d and d[0]["status"] == "accepted" and d[0]["created_duo_id"] == P, d)
    s, d = u12.get(f"app_user?select=active_duo_id&id=eq.{u12.id}")
    t.check("accepter active duo set by RPC", d and d[0]["active_duo_id"] == P, d)
    code2 = invite_code()
    u11.post("duo_invite", {"code": code2, "creator_user_id": u11.id, "status": "pending"})
    s, d = u11.patch(f"duo_invite?code=eq.{code2}", {"status": "cancelled"})
    t.check("creator can cancel own pending invite", s == 200 and d and d[0]["status"] == "cancelled", (s, d))

    Q = make_duo(u13, u14)
    R = make_duo(u15, u16)
    S = make_duo(u17, u18)
    Tduo = make_duo(u11, u15)  # u11 is in P and T; u15 is in R and T
    for usr, duo in ((u11, P), (u12, P), (u13, Q), (u14, Q), (u15, R), (u16, R), (u17, S), (u18, S)):
        set_active(usr, duo)
    s, me = u15.get(f"app_user?select=active_duo_id&id=eq.{u15.id}")
    t.check("set_active_duo switches between a user's duos", me and me[0]["active_duo_id"] == R, me)
    s, d = u11.rpc("my_duos")
    t.check("my_duos lists both of a multi-duo user's duos", s == 200 and {r["id"] for r in d} == {P, Tduo}, (s, d))

    # ================= 2. duo_profile =================
    s, d = u11.post("duo_profile", {"member_a": u11.id, "member_b": u17.id})
    t.check("2: direct duo_profile insert with arbitrary partner rejected", s >= 400, (s, d))
    for col, val in (("member_b", u13.id), ("reliability_score", 99), ("status", "cancelled"), ("member_a", u17.id)):
        s, d = u11.patch(f"duo_profile?id=eq.{P}", {col: val})
        t.check(f"2: member cannot update duo_profile.{col}", denied(s, d), (s, d))
    s, d = u11.get(f"duo_profile?select=member_a,member_b,status,reliability_score&id=eq.{P}")
    t.check("2: duo_profile protected columns unchanged", d and d[0]["member_a"] == u11.id
            and d[0]["member_b"] == u12.id and d[0]["status"] == "active" and d[0]["reliability_score"] != 99, d)
    s, d = u11.patch(f"duo_profile?id=eq.{P}", {"bio": "hardening test", "active_week": 202652, "photos": []})
    t.check("2: member can update bio/active_week/photos", s == 200 and d and d[0]["bio"] == "hardening test", (s, d))
    s, d = u12.patch(f"duo_profile?id=eq.{P}", {"bio": "partner edit"})
    t.check("2: other member has equal edit rights", s == 200 and d and d[0]["bio"] == "partner edit", (s, d))
    s, d = u11.patch(f"duo_profile?id=eq.{Q}", {"bio": "pwned"})
    t.check("2: non-member cannot update bio", denied(s, d), (s, d))
    s, d = u13.delete(f"duo_profile?id=eq.{Q}")
    s2, d2 = u14.get(f"duo_profile?select=id&id=eq.{Q}")
    t.check("2: direct delete blocked (leave_duo only)", denied(s, d) and len(d2) == 1, (s, d, d2))

    # ================= 11. app_user =================
    s, d = u11.patch(f"app_user?id=eq.{u11.id}", {"active_duo_id": Q})
    t.check("11: direct active_duo_id update rejected", s >= 400, (s, d))
    s, d = u11.patch(f"app_user?id=eq.{u11.id}", {"email": "evil@x.edu"})
    t.check("11: email update rejected", s >= 400, (s, d))
    s, d = u11.patch(f"app_user?id=eq.{u13.id}", {"name": "pwned"})
    t.check("11: cannot update another user's row", denied(s, d), (s, d))
    s, d = u11.patch(f"app_user?id=eq.{u11.id}", {"name": "Eleven"})
    t.check("11: name update allowed", s == 200 and d and d[0]["name"] == "Eleven", (s, d))
    u11.name = "Eleven"  # pool users are shared across suites
    s, d = u11.rpc("set_active_duo", {"p_duo_id": Q})
    s2, me = u11.get(f"app_user?select=active_duo_id&id=eq.{u11.id}")
    t.check("set_active_duo rejects non-member duo", s >= 400 and me[0]["active_duo_id"] == P, (s, d, me))

    # ================= 6. like_intent validation =================
    s, d = u11.like(P, P)
    t.check("6: like self (target = from) rejected", s >= 400, (s, d))
    s, d = u11.like(P, Tduo)
    t.check("6: like a duo the actor is also in rejected", s >= 400, (s, d))
    s, d = u11.like(P, new_uuid())
    t.check("6: like non-existent target rejected", s >= 400, (s, d))
    s, d = u11.like(Q, P)
    t.check("6: like from a duo you're not in rejected", s >= 400, (s, d))
    s, d = u11.post("like_intent", {"from_duo_id": P, "target_duo_id": Q, "actor_user_id": u12.id})
    t.check("6: like as your partner (spoofed actor) rejected", s >= 400, (s, d))
    s, d = u13.get(f"like_intent?select=id&from_duo_id=eq.{P}")
    t.check("6: outsiders cannot read a duo's like intents", s == 200 and d == [], d)

    # ================= both-must-like -> match, consume (9) =================
    s, _ = u11.like(P, Q)
    t.check("like_intent u11 P->Q accepted", s in OK, s)
    s, d = u11.get(f"duo_like?select=id&from_duo_id=eq.{P}&to_duo_id=eq.{Q}")
    t.check("one member's like is not a duo_like", d == [], d)
    u12.like(P, Q)
    s, d = u11.get(f"duo_like?select=id&from_duo_id=eq.{P}&to_duo_id=eq.{Q}")
    t.check("both members -> duo_like", len(d) == 1, d)
    s, d = u11.post("duo_like", {"from_duo_id": P, "to_duo_id": R})
    t.check("duo_like cannot be inserted directly", s >= 400, (s, d))
    s, d = u11.post("match", {"duo_a": P, "duo_b": S})
    t.check("match cannot be inserted directly", s >= 400, (s, d))
    u13.like(Q, P)
    u14.like(Q, P)
    d = matches_between(u11, P, Q)
    t.check("mutual duo_likes -> match", len(d) == 1 and d[0]["status"] == "active", d)
    MPQ = d[0]["id"]
    s, li = u11.get(f"like_intent?select=id&from_duo_id=eq.{P}&target_duo_id=eq.{Q}")
    s2, li2 = u13.get(f"like_intent?select=id&from_duo_id=eq.{Q}&target_duo_id=eq.{P}")
    s3, dl = u11.get(f"duo_like?select=id&{pair_filter('from_duo_id', 'to_duo_id', P, Q)}")
    t.check("9: match consumed like_intent + duo_like rows", li == [] and li2 == [] and dl == [], (li, li2, dl))
    s, d = u17.get(f"match?select=id&id=eq.{MPQ}")
    t.check("outsider cannot read the match", s == 200 and d == [], d)

    # ================= 1. match update =================
    s, d = u11.patch(f"match?id=eq.{MPQ}", {"duo_b": R})
    t.check("1: cannot repoint match duo_b", denied(s, d), (s, d))
    s, d = u11.patch(f"match?id=eq.{MPQ}", {"meetup_name": "Evil", "meetup_lat": 1, "meetup_lng": 1})
    t.check("1: cannot write meetup_* directly", denied(s, d), (s, d))
    s, d = u11.patch(f"match?id=eq.{MPQ}", {"status": "completed"})
    t.check("1: cannot set status=completed", denied(s, d), (s, d))
    s, d = u17.patch(f"match?id=eq.{MPQ}", {"status": "cancelled"})
    t.check("1: outsider cannot cancel the match", denied(s, d), (s, d))
    s, d = u17.rpc("set_meetup_spot", {"p_match_id": MPQ, "p_name": "Evil", "p_address": "x", "p_lat": 0, "p_lng": 0})
    t.check("1: outsider cannot set_meetup_spot", s >= 400, (s, d))
    s, d = u11.rpc("set_meetup_spot", {"p_match_id": MPQ, "p_name": "Plein Air Cafe", "p_address": "5751 S Woodlawn",
                                       "p_lat": 41.79, "p_lng": -87.6})
    s2, d2 = u13.get(f"match?select=duo_b,status,meetup_name&id=eq.{MPQ}")
    t.check("match state intact + set_meetup_spot works", s in OK and d2 and d2[0]["meetup_name"] == "Plein Air Cafe"
            and d2[0]["status"] == "active" and d2[0]["duo_b"] in (P, Q), (s, d, d2))

    # ================= 7. chat + check-in =================
    s, d = u11.post("chat_message", {"match_id": MPQ, "sender_user_id": u11.id, "body": "hi"})
    t.check("chat send on active match", s in OK and d and d[0]["body"] == "hi", (s, d))
    s, d = u17.post("chat_message", {"match_id": MPQ, "sender_user_id": u17.id, "body": "intrude"})
    t.check("7: chat send by non-participant rejected", s >= 400, (s, d))
    s, d = u17.get(f"chat_message?select=body&match_id=eq.{MPQ}")
    t.check("7: non-participant cannot read chat", s == 200 and d == [], d)
    s, ci = u11.rpc("open_check_in", {"p_match_id": MPQ})
    t.check("open_check_in works", s == 200 and ci.get("id") and ci.get("code") is None, (s, ci))
    s, d = u17.rpc("open_check_in", {"p_match_id": MPQ})
    t.check("7: outsider cannot open_check_in", s >= 400 and "not_participant" in str(d), (s, d))
    s, d = u17.get(f"check_in_code?select=code&check_in_id=eq.{ci['id']}")
    t.check("7: outsider cannot read check-in codes", s == 200 and d == [], d)
    s, d = u17.rpc("checkin_arrive", {"p_match_id": MPQ, "p_code": "PINE"})
    t.check("7: outsider cannot checkin_arrive", s >= 400 and "not_participant" in str(d), (s, d))
    s, d = u11.patch(f"check_in?id=eq.{ci['id']}", {"status": "complete", "arrived": {P: True, Q: True}})
    s2, d2 = u11.get(f"check_in?select=status,arrived&id=eq.{ci['id']}")
    t.check("7: check_in not directly writable", denied(s, d) and d2[0]["status"] == "open"
            and d2[0]["arrived"] == {}, (s, d, d2))
    s, d = u11.post("check_in_code", {"check_in_id": ci["id"], "duo_id": P, "code": "PINE"})
    t.check("7: check_in_code not directly insertable", s >= 400, (s, d))
    s, qc = u13.get(f"check_in_code?select=code&check_in_id=eq.{ci['id']}")
    s, d = u11.rpc("checkin_arrive", {"p_match_id": MPQ, "p_code": qc[0]["code"]})
    t.check("checkin_arrive with other duo's code", s == 200 and d.get("result") == "ok", (s, d))

    # ================= 4. photos (Storage RLS + signed URLs) =================
    def upload(usr, duo):
        name = f"{duo}/{new_uuid()}.jpg"
        s, d = req("POST", f"/storage/v1/object/duo-photos/{name}", usr.token, raw=b"\xff\xd8\xff\xd9",
                   ctype="image/jpeg")
        if s in OK:
            t.photos.append((usr, name))
        return s, d, name

    def sign(usr, name, expires=3600):
        return req("POST", f"/storage/v1/object/sign/duo-photos/{name}", usr.token, {"expiresIn": expires})

    s, d, qphoto = upload(u13, Q)
    t.check("member uploads photo to own duo folder", s in OK, (s, d))
    s, d, _ = upload(u11, Q)
    t.check("4: non-member cannot upload into other duo folder", s >= 400, (s, d))
    s, d = req("GET", f"/storage/v1/object/public/duo-photos/{qphoto}")
    t.check("4: bucket is private (public URL fails)", s >= 400, s)
    s, d = req("GET", f"/storage/v1/object/duo-photos/{qphoto}")
    t.check("4: anonymous download fails", s >= 400, s)
    s, d = sign(u17, qphoto)
    t.check("4: other user can sign active duo photo", s == 200 and "signedURL" in str(d), (s, d))
    if s == 200:
        s2, body = req("GET", "/storage/v1" + d["signedURL"])
        t.check("4: signed URL downloads", s2 == 200, s2)
    req("DELETE", "/storage/v1/object/duo-photos", u17.token, {"prefixes": [qphoto]})
    s2, d2 = sign(u13, qphoto)
    t.check("4: non-member cannot delete other duo photo", s2 == 200, (s2, d2))
    s, d, rphoto = upload(u15, R)

    # ================= 5. block =================
    u15.like(R, S)
    u16.like(R, S)
    u17.like(S, R)
    u18.like(S, R)
    d = matches_between(u15, R, S)
    t.check("R<->S match formed", len(d) == 1 and d[0]["status"] == "active", d)
    MRS = d[0]["id"]
    s, d = u17.get(f"duo_profile?select=id&id=eq.{R}")
    t.check("pre-block: S member sees R", len(d) == 1, d)
    s, d = u11.post("block", {"blocker_duo_id": Q, "blocked_duo_id": S})
    t.check("5: cannot block on behalf of a duo you're not in", s >= 400, (s, d))
    s, d = u15.post("block", {"blocker_duo_id": R, "blocked_duo_id": S})
    t.check("block insert (Swift path)", s in OK, (s, d))
    s, d = u15.get(f"match?select=status&id=eq.{MRS}")
    t.check("5: block cancelled the active match (trigger)", d and d[0]["status"] == "cancelled", d)
    s, d = u15.patch(f"match?id=eq.{MRS}", {"status": "cancelled"}, prefer="return=minimal")
    t.check("Swift blockMatch follow-up cancel is a harmless no-op", s in OK, (s, d))
    s, d = u17.get(f"duo_profile?select=id&id=eq.{R}")
    t.check("5: blocked side cannot read blocker duo", d == [], d)
    s, d = u15.get(f"duo_profile?select=id&id=eq.{S}")
    t.check("5: blocker cannot read blocked duo", d == [], d)
    s, d = u11.get(f"duo_profile?select=id&id=eq.{S}")
    t.check("5: uninvolved user still reads S", len(d) == 1, d)
    s, d = u16.get(f"duo_profile?select=id&id=eq.{S}")
    t.check("5: blocker's partner also can't read S", d == [], d)
    s, d = u17.get(f"duo_profile?select=id&id=eq.{Tduo}")
    t.check("5: blocker member's other duo still visible (block is duo-level)", len(d) == 1, d)
    s, d = sign(u17, rphoto)
    t.check("4/5: blocked side cannot sign blocker photo", s != 200, (s, d))
    s, d = u17.like(S, R)
    t.check("5: like across block rejected", s >= 400, (s, d))
    s, d = u17.post("chat_message", {"match_id": MRS, "sender_user_id": u17.id, "body": "still here?"})
    t.check("7: chat on cancelled match rejected", s >= 400, (s, d))
    s, d = u17.patch(f"match?id=eq.{MRS}", {"status": "active"})
    t.check("1: cannot revive cancelled match", denied(s, d), (s, d))
    s, d = u15.patch(f"block?blocker_duo_id=eq.{R}", {"blocked_duo_id": Q})
    t.check("5: block rows not updatable", denied(s, d), (s, d))
    s, d = u17.get(f"block?select=blocker_duo_id&blocked_duo_id=eq.{S}")
    t.check("5: blocked side cannot see who blocked them", s == 200 and d == [], d)

    # ================= 1/9. client cancel + 7-day rematch guard =================
    s, d = u13.patch(f"match?id=eq.{MPQ}", {"status": "cancelled"})
    t.check("1: member can cancel active match", s == 200 and d and d[0]["status"] == "cancelled", (s, d))
    u11.like(P, Q)
    u12.like(P, Q)
    u13.like(Q, P)
    u14.like(Q, P)
    d = matches_between(u11, P, Q)
    s2, dl = u11.get(f"duo_like?select=id&{pair_filter('from_duo_id', 'to_duo_id', P, Q)}")
    s3, li = u11.get(f"like_intent?select=id&from_duo_id=eq.{P}&target_duo_id=eq.{Q}")
    t.check("9: 7-day guard holds (no 2nd match), rows consumed", len(d) == 1 and d[0]["status"] == "cancelled"
            and dl == [] and li == [], (d, dl, li))

    # ================= 8. report =================
    s, d = u11.post("report", {"reporter_user_id": u11.id, "target_duo_id": Q, "match_id": MPQ, "reason": "test"},
                    prefer="return=minimal")
    t.check("report insert", s in OK, (s, d))
    s, d = u11.post("report", {"reporter_user_id": u13.id, "target_duo_id": S, "reason": "spoof"},
                    prefer="return=minimal")
    t.check("8: cannot file a report as someone else", s >= 400, (s, d))
    s, d = u11.post("report", {"reporter_user_id": u11.id, "reason": "no target"}, prefer="return=minimal")
    t.check("8: report without target rejected", s >= 400, (s, d))
    s, d = u13.get("report?select=id")
    t.check("8: reports not readable by clients", s == 200 and d == [] or s >= 400, (s, d))

    # ================= 0011. leave_duo =================
    # Client removes photos before leave_duo (Storage RLS still sees a member).
    for usr, name in t.photos:
        s, d = req("DELETE", "/storage/v1/object/duo-photos", usr.token, {"prefixes": [name]})
        t.check("member can delete own duo photo", s == 200 and isinstance(d, list) and len(d) == 1, (s, d))
    t.photos.clear()
    s, d = u17.rpc("leave_duo", {"p_duo_id": Q})
    s2, d2 = u14.get(f"duo_profile?select=id&id=eq.{Q}")
    t.check("leave_duo by non-member rejected", s >= 400 and len(d2) == 1, (s, d, d2))
    s, d = u13.rpc("leave_duo", {"p_duo_id": Q})
    s2, d2 = u14.get(f"duo_profile?select=id&id=eq.{Q}")
    t.check("leave_duo succeeds with a report targeting the duo", s == 200 and d2 == [], (s, d, d2))
    s, d = u15.rpc("leave_duo", {"p_duo_id": R})
    s2, me = u15.get(f"app_user?select=active_duo_id&id=eq.{u15.id}")
    t.check("leave_duo falls back to the user's other active duo", s == 200 and me and me[0]["active_duo_id"] == Tduo,
            (s, d, me))
