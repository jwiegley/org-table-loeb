#!/usr/bin/env bash
# Re-indent all Emacs Lisp files to match Emacs standard indentation.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

for f in "$PROJECT_DIR"/*.el; do
  [ -f "$f" ] || continue
  echo "Formatting: $(basename "$f")"
  emacs -Q --batch \
    --eval "(progn
              (require 'cl-lib)
              (find-file \"$f\")
              (emacs-lisp-mode)
              (setq indent-tabs-mode nil)
              (indent-region (point-min) (point-max))
              (delete-trailing-whitespace)
              (save-buffer)
              (kill-emacs))"
done

echo "Done."
