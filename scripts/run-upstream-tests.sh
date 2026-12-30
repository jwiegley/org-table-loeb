#!/usr/bin/env bash
# Run Org's own testing/lisp/test-org-table.el with the loeb engine.
#
# Usage: scripts/run-upstream-tests.sh /path/to/org-mode [classic]
#
# The Org tree is not modified: its lisp directory is copied to a
# temporary directory where org-loaddefs.el is generated, which the
# upstream tests need for autoloads.  Each run is a fresh `emacs -Q
# --batch'.  The tests run three times: with the classic engine as
# a baseline, with the loeb engine reproducing a classic pass, and
# with the loeb engine resolving forward references (its default).
set -euo pipefail

ORG="${1:-${ORG_MODE_SRC:-}}"
[ -n "$ORG" ] || { echo "usage: $0 /path/to/org-mode" >&2; exit 2; }
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cp -R "$ORG/lisp" "$TMP/lisp"
chmod -R u+w "$TMP/lisp"
emacs -Q --batch \
  --eval "(loaddefs-generate \"$TMP/lisp\" \"$TMP/lisp/org-loaddefs.el\")" \
  >/dev/null 2>&1

status=0
run() {
  echo "== $1"
  env LOEB_ENGINE="$2" LOEB_FORWARD="$3" emacs -Q --batch \
    -L "$TMP/lisp" -L "$ORG/testing" -L "$ORG/testing/lisp" -L "$PROJECT_DIR" \
    -l "$SCRIPT_DIR/run-upstream-tests.el" 2>&1 \
    | grep -E '^(Ran |Engine:|   FAILED)' || true
  [ "${PIPESTATUS[0]}" -eq 0 ] || status=1
}
run "classic engine (baseline)" classic ""
run "loeb engine, classic pass order" loeb ""
run "loeb engine, forward references resolved" loeb t
exit $status
