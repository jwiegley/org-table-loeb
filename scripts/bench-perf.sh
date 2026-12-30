#!/usr/bin/env bash
# Measure seconds and allocation of both engines, one Emacs per case.
#
# Usage: scripts/bench-perf.sh /path/to/org-mode OUTPUT.jsonl [REGEXP]
#
# The Org tree is not modified: its lisp directory and org-table-loeb.el
# are copied to a temporary directory and byte-compiled there.  With
# REGEXP only the cases whose identifier matches are run.  A case which
# runs longer than BENCH_TIMEOUT seconds (default 1800) is killed and
# recorded as such.  With BENCH_MAX_LOAD set, each case waits until the
# one-minute load average is below it, at most BENCH_LOAD_WAIT seconds
# (default 900); the load is recorded with every case.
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

wait_for_quiet() {
  [ -n "${BENCH_MAX_LOAD:-}" ] || return 0
  local waited=0
  while [ "$waited" -lt "${BENCH_LOAD_WAIT:-900}" ] &&
        ! awk -v l="$(load1)" -v m="$BENCH_MAX_LOAD" 'BEGIN { exit !(l < m) }'; do
    sleep 10
    waited=$((waited + 10))
  done
}

: >"$OUT"
status=0
for id in $(run -f bench-perf-list 2>/dev/null | grep -E -- "$ONLY"); do
  wait_for_quiet
  echo "$id (load $(load1))" >&2
  if line="$("$TIMEOUT" -s KILL "$LIMIT" \
       emacs -Q --batch -L "$TMP/lisp" -l "$SCRIPT_DIR/bench-perf.el" \
       --eval "(bench-perf-case \"$id\")" 2>"$TMP/err")"; then
    echo "$line" >>"$OUT"
  else
    status=1
    echo "  failed or killed" >&2
    tail -3 "$TMP/err" >&2 || true
    echo "{\"id\":\"$id\",\"timeout\":true}" >>"$OUT"
  fi
done
exit $status
