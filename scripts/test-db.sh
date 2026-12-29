#!/usr/bin/env bash
# Roomeet backend test suite (Supabase RLS, triggers, RPCs).
#   scripts/test-db.sh                  # all suites
#   scripts/test-db.sh flow|security|checkin|race [...]
# Targets the project in oneshot/oneshot/Config/Environment.swift unless
# SUPABASE_URL / SUPABASE_ANON_KEY are set. Creates throwaway users — never
# point it at production. Exit code is non-zero if any check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 -I supabase/tests/run_all.py "$@"
