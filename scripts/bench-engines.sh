#!/usr/bin/env bash
# Time both engines on the same tables, byte-compiled as users run them.
#
# Usage: scripts/bench-engines.sh /path/to/org-mode [OUTPUT.json]
#
# The Org tree is not modified: its lisp directory and org-table-loeb.el
# are copied to a temporary directory and byte-compiled there.  Set
# BENCH_INTERPRETED=1 to load everything from source instead.
set -euo pipefail

ORG="${1:-${ORG_MODE_SRC:-}}"
[ -n "$ORG" ] || { echo "usage: $0 /path/to/org-mode [OUTPUT.json]" >&2; exit 2; }
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
export BENCH_JSON="${2:-}"

if [ -n "${BENCH_INTERPRETED:-}" ]; then
  rm -f "$PROJECT_DIR"/*.elc
  exec emacs -Q --batch -L "$ORG/lisp" -L "$PROJECT_DIR" \
    -l "$SCRIPT_DIR/bench-engines.el" 2>/dev/null
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp -R "$ORG/lisp" "$TMP/lisp"
chmod -R u+w "$TMP/lisp"
cp "$PROJECT_DIR/org-table-loeb.el" "$TMP/lisp/"
(cd "$TMP/lisp" &&
   emacs -Q --batch -L . --eval '(setq byte-compile-warnings nil)' \
     -f batch-byte-compile ./*.el >/dev/null 2>&1)
emacs -Q --batch -L "$TMP/lisp" -l "$SCRIPT_DIR/bench-engines.el" 2>/dev/null
