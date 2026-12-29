"""Concurrency: simultaneous completing likes must create exactly one match
(0013 advisory lock on the duo pair), and simultaneous open_check_in calls
must converge on one check-in with exactly two codes (0009).
"""
import threading

from lib import Suite, make_duo, matches_between

ITERATIONS = 4


def run():
    return Suite("race").execute(_run)


def concurrently(*calls):
    """Run callables at the same instant; return their results in order."""
    out = [None] * len(calls)
    barrier = threading.Barrier(len(calls))

    def go(i, fn):
        barrier.wait()
        out[i] = fn()

    th = [threading.Thread(target=go, args=(i, fn)) for i, fn in enumerate(calls)]
    [x.start() for x in th]
    [x.join() for x in th]
    return out


def _run(t):
    a1, a2, b1, b2 = t.new_users(4)
    for it in range(ITERATIONS):
        P = make_duo(a1, a2)
        Q = make_duo(b1, b2)
        if it % 2 == 0:
            # Two first likes, then the two completing taps at the same instant.
            a1.like(P, Q)
            b1.like(Q, P)
            res = concurrently(lambda: a2.like(P, Q), lambda: b2.like(Q, P))
            label = "2 completing likes"
        else:
            # All four taps at once.
            res = concurrently(lambda: a1.like(P, Q), lambda: a2.like(P, Q),
                               lambda: b1.like(Q, P), lambda: b2.like(Q, P))
            label = "4 simultaneous likes"
        m = matches_between(a1, P, Q)
        t.check(f"iteration {it + 1}: {label} -> exactly one active match",
                all(s < 400 for s, _ in res) and len(m) == 1 and m[0]["status"] == "active",
                ([s for s, _ in res], m))

        if it == ITERATIONS - 1 and len(m) == 1:
            M = m[0]["id"]
            r = concurrently(lambda: a1.rpc("open_check_in", {"p_match_id": M}),
                             lambda: b1.rpc("open_check_in", {"p_match_id": M}))
            ids = {x[1].get("id") for x in r if x[0] == 200 and isinstance(x[1], dict)}
            ca = cb = []
            if len(ids) == 1:
                cid = ids.pop()
                _, ca = a2.get(f"check_in_code?select=duo_id&check_in_id=eq.{cid}")
                _, cb = b2.get(f"check_in_code?select=duo_id&check_in_id=eq.{cid}")
            _, rows = a1.get(f"check_in?select=id&match_id=eq.{M}")
            t.check("simultaneous open_check_in -> one check-in, one code per duo",
                    len(rows) == 1 and len(ca) == 1 and len(cb) == 1 and ca[0]["duo_id"] == P
                    and cb[0]["duo_id"] == Q, (r, rows, ca, cb))

        # Reset for the next iteration.
        a1.rpc("leave_duo", {"p_duo_id": P})
        b1.rpc("leave_duo", {"p_duo_id": Q})
