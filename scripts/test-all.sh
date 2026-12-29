#!/usr/bin/env bash
# Run every test suite: backend (supabase/tests, against the project in
# Environment.swift) then iOS unit tests (on the "Roomeet Tests" simulator).
# Runs both even if the first fails; exits non-zero if either failed.
set -u
cd "$(dirname "$0")/.."

db=0; ios=0
echo "════ Backend (scripts/test-db.sh) ════"
scripts/test-db.sh || db=$?
echo
echo "════ iOS unit tests (scripts/test-ios.sh) ════"
scripts/test-ios.sh || ios=$?

echo
echo "════ Result ════"
[ $db -eq 0 ]  && echo "backend: PASS" || echo "backend: FAIL (exit $db)"
[ $ios -eq 0 ] && echo "iOS:     PASS" || echo "iOS:     FAIL (exit $ios)"
[ $db -eq 0 ] && [ $ios -eq 0 ]
