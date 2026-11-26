# shellcheck shell=bash
# Shared test helpers. Source it: . "$(dirname "$0")/lib.sh"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# A visible skip on stdout, so run-all output shows what did not run.
skip() { printf 'SKIP %s: %s\n' "$(basename "$0" .sh)" "$*"; }
