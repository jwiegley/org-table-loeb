#!/usr/bin/env bash
# Differential fuzzing of the loeb engine against the classic engine.
#
# Usage: scripts/fuzz.sh /path/to/org-mode [FIRST [COUNT [CHUNK]]]
#
# Seeds FIRST .. FIRST+COUNT-1 are checked in fresh `emacs -Q --batch'
# processes of CHUNK seeds each.  A process that does not finish in
# time is killed and the seed it was running is reported as HANG;
# the classic engine does not terminate on some inputs.  Exit status
# is 0 when no seed diverges or hangs.
#
# Set ORG_LISP_DIR to a byte-compiled copy of the Org lisp directory
# to run several times faster.
set -uo pipefail

ORG="${1:-${ORG_MODE_SRC:-}}"
[ -n "$ORG" ] || { echo "usage: $0 /path/to/org-mode [FIRST [COUNT [CHUNK]]]" >&2; exit 2; }
FIRST="${2:-1}"
COUNT="${3:-2000}"
CHUNK="${4:-500}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG="$(mktemp)"
trap 'rm -f "$LOG"' EXIT

next=$FIRST
end=$((FIRST + COUNT))
diverged=0
hung=0
while [ "$next" -lt "$end" ]; do
  n=$((end - next)); [ "$n" -gt "$CHUNK" ] && n=$CHUNK
  timeout -s KILL $((60 + n)) emacs -Q --batch \
    -L "${ORG_LISP_DIR:-$ORG/lisp}" -L "$ORG/testing" -L "$PROJECT_DIR" \
    -l org-test -l "$PROJECT_DIR/test-org-table-loeb-fuzz.el" \
    -f fuzz-diff-batch "$next" "$n" 2>"$LOG" | grep -E '^(DIVERGE|DEPTH|checked)' \
    | tee -a "$LOG.out"
  rc=${PIPESTATUS[0]}
  if [ "$rc" -eq 137 ]; then
    seed="$(grep -E '^seed [0-9]+$' "$LOG" | tail -1 | cut -d' ' -f2)"
    echo "HANG $seed"
    hung=$((hung + 1))
    next=$((seed + 1))
  else
    next=$((next + n))
  fi
done
diverged="$(grep -c '^DIVERGE' "$LOG.out" || true)"
deep="$(grep -c '^DEPTH' "$LOG.out" || true)"
rm -f "$LOG.out"
echo "total: $COUNT seeds from $FIRST, $diverged divergences, $hung hangs, $deep skipped (Lisp nesting exhausted)"
[ "$diverged" -eq 0 ] && [ "$hung" -eq 0 ]
