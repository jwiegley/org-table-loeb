#!/usr/bin/env bash
# Generate code coverage report using undercover.el.
# Outputs an lcov report to coverage/lcov.info.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
COVERAGE_DIR="$PROJECT_DIR/coverage"

ORG_LISP="${ORG_MODE_SRC:-}/lisp"
ORG_TEST="${ORG_MODE_SRC:-}/testing"

mkdir -p "$COVERAGE_DIR"

# Remove byte-compiled files so undercover can instrument the source.
rm -f "$PROJECT_DIR"/*.elc

emacs -Q --batch \
  -L "$PROJECT_DIR" \
  ${ORG_MODE_SRC:+-L} ${ORG_MODE_SRC:+"$ORG_LISP"} \
  ${ORG_MODE_SRC:+-L} ${ORG_MODE_SRC:+"$ORG_TEST"} \
  --eval "
(condition-case err
    (progn
      (require 'undercover)
      (setq undercover-force-coverage t)
      (undercover \"org-table-loeb.el\"
                  (:report-format 'lcov)
                  (:report-file \"$COVERAGE_DIR/lcov.info\")
                  (:send-report nil))
      (require 'org-table-loeb)
      ;; Pre-load org-element for raw Org source trees that lack
      ;; org-loaddefs.el (the autoload file).  Without this, entering
      ;; org-mode fails because org-element-cache-reset is void.
      (unless (fboundp 'org-element-cache-reset)
        (require 'org-element))
      (require 'org-test)
      (load \"$PROJECT_DIR/test-org-table-loeb.el\" nil t)
      (ert-run-tests-batch-and-exit))
  (error
   (message \"Coverage generation failed: %S\" err)
   (message \"Is undercover.el available? Run inside 'nix develop'.\")
   (kill-emacs 1)))"

echo "Coverage report: $COVERAGE_DIR/lcov.info"

# Print summary if lcov is available
if command -v lcov &>/dev/null; then
  lcov --summary "$COVERAGE_DIR/lcov.info" 2>/dev/null || true
elif [ -f "$COVERAGE_DIR/lcov.info" ]; then
  # Parse lcov.info for a rough line count
  total=$(grep -c "^DA:" "$COVERAGE_DIR/lcov.info" 2>/dev/null || echo 0)
  hit=$(grep "^DA:" "$COVERAGE_DIR/lcov.info" 2>/dev/null | grep -cv ",0$" || echo 0)
  if [ "$total" -gt 0 ]; then
    pct=$((hit * 100 / total))
    echo "Line coverage: $hit/$total ($pct%)"
  fi
fi
