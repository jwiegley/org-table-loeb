#!/usr/bin/env bash
# Measure seconds and allocation of both engines, one Emacs per case.
#
# Usage: scripts/bench-perf.sh /path/to/org-mode OUTPUT.jsonl [REGEXP]
#
# The Org tree is not modified: its lisp directory and org-table-loeb.el
# are copied to a temporary directory and byte-compiled there.  With
# REGEXP only the cases whose identifier matches are run.  A case which
# runs longer than BENCH_TIMEOUT seconds (default 1800) is killed and
# recorded as such.  The one-minute load average before and after a case
# is recorded with it.  With BENCH_MAX_LOAD set, a case starts only when
# the load is below it, and is measured again when the load was not
# below it both before and after; after BENCH_LOAD_RETRIES attempts
# (default 20) the case is recorded as not measured.
set -euo pipefail

ORG="${1:-}"
OUT="${2:-}"
ONLY="${3:-.}"
[ -n "$ORG" ] && [ -n "$OUT" ] || {
  echo "usage: $0 /path/to/org-mode OUTPUT.jsonl [REGEXP]" >&2
  exit 2
}
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LIMIT="${BENCH_TIMEOUT:-1800}"
TIMEOUT="$(command -v timeout || command -v gtimeout)"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp -R "$ORG/lisp" "$TMP/lisp"
chmod -R u+w "$TMP/lisp"
cp "$PROJECT_DIR/org-table-loeb.el" "$TMP/lisp/"
(cd "$TMP/lisp" &&
   emacs -Q --batch -L . --eval '(setq byte-compile-warnings nil)' \
     -f batch-byte-compile ./*.el >/dev/null 2>&1)
for f in org-table-formula org-table-loeb; do
  [ -f "$TMP/lisp/$f.elc" ] || { echo "$f.el did not compile" >&2; exit 1; }
done

run() {
  emacs -Q --batch -L "$TMP/lisp" -l "$SCRIPT_DIR/bench-perf.el" "$@"
}

load1() {
  uptime | sed -e 's/.*load averages*: *//' -e 's/[, ].*//'
}

below_max() {
  awk -v l="$1" -v m="$BENCH_MAX_LOAD" 'BEGIN { exit !(l < m) }'
}

wait_for_quiet() {
  [ -n "${BENCH_MAX_LOAD:-}" ] || return 0
  until below_max "$(load1)"; do
    sleep 10
  done
}

# Whether the loads recorded in the result line $1 are below the limit.
quiet_result() {
  [ -n "${BENCH_MAX_LOAD:-}" ] || return 0
  local before after
  before="$(printf '%s' "$1" | sed -n 's/.*"load_before":\([0-9.e+-]*\).*/\1/p')"
  after="$(printf '%s' "$1" | sed -n 's/.*"load_after":\([0-9.e+-]*\).*/\1/p')"
  [ -n "$before" ] && [ -n "$after" ] &&
    below_max "$before" && below_max "$after"
}

measure() {
  "$TIMEOUT" -s KILL "$LIMIT" \
    emacs -Q --batch -L "$TMP/lisp" -l "$SCRIPT_DIR/bench-perf.el" \
    --eval "(bench-perf-case \"$1\")" 2>"$TMP/err"
}

: >"$OUT"
status=0
for id in $(run -f bench-perf-list 2>/dev/null | grep -E -- "$ONLY"); do
  tries=0
  while :; do
    tries=$((tries + 1))
    wait_for_quiet
    echo "$id (load $(load1), attempt $tries)" >&2
    if ! line="$(measure "$id")"; then
      status=1
      echo "  failed or killed" >&2
      tail -3 "$TMP/err" >&2 || true
      echo "{\"id\":\"$id\",\"timeout\":true}" >>"$OUT"
      break
    fi
    if quiet_result "$line"; then
      echo "$line" >>"$OUT"
      break
    fi
    echo "  load not below $BENCH_MAX_LOAD during the case" >&2
    if [ "$tries" -ge "${BENCH_LOAD_RETRIES:-20}" ]; then
      status=1
      echo "{\"id\":\"$id\",\"timeout\":true,\"loaded\":true}" >>"$OUT"
      break
    fi
  done
done
exit $status
