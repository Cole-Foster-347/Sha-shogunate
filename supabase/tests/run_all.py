"""Run the Roomeet backend suites. Usage: run_all.py [flow|security|checkin|race ...]

Exit code 0 only if every check in every selected suite passed.
"""
import os
import sys
import time

sys.dont_write_bytecode = True  # keep __pycache__ out of the repo
# python3 -I drops the script dir from sys.path; add this directory explicitly.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import lib  # noqa: E402
import test_checkin  # noqa: E402
import test_flow  # noqa: E402
import test_race  # noqa: E402
import test_security  # noqa: E402

SUITES = {
    "flow": test_flow,
    "security": test_security,
    "checkin": test_checkin,
    "race": test_race,
}


def main(argv):
    names = argv or list(SUITES)
    unknown = [n for n in names if n not in SUITES]
    if unknown:
        print(f"unknown suite(s): {', '.join(unknown)}. Choose from: {', '.join(SUITES)}")
        return 2

    print(f"Roomeet DB tests -> project {lib.project_ref()}  (run id {lib.RUN_ID})")
    start = time.monotonic()
    summary = []
    try:
        for name in names:
            print(f"\n=== {name} ===", flush=True)
            t0 = time.monotonic()
            suite = SUITES[name].run()
            summary.append((name, suite.passed, suite.failed, time.monotonic() - t0))
    finally:
        lib.POOL.cleanup()

    total_pass = sum(p for _, p, _, _ in summary)
    total_fail = sum(len(f) for _, _, f, _ in summary)
    print("\n=== summary ===")
    for name, p, f, secs in summary:
        print(f"{'PASS' if not f else 'FAIL'}  {name:<9} {p}/{p + len(f)} passed  ({secs:.1f}s)")
        for n in f:
            print(f"        failed: {n}")
    print(f"\n{total_pass} passed, {total_fail} failed in {time.monotonic() - start:.1f}s")
    return 1 if total_fail else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
