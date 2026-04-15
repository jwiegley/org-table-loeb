#!/usr/bin/env bash
# Check for performance regressions against a stored baseline.
#
# Usage:
#   scripts/check-perf.sh          # compare current benchmarks to baseline
#   scripts/check-perf.sh update   # regenerate baseline from current timings
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BASELINE="$PROJECT_DIR/benchmark-baseline.json"
RESULTS="$PROJECT_DIR/benchmark-results.json"
THRESHOLD="1.05"  # 5% regression allowed

ORG_LISP="${ORG_MODE_SRC:-}/lisp"
ORG_TEST="${ORG_MODE_SRC:-}/testing"

if ! command -v emacs &>/dev/null; then
  echo "Skipping benchmark: emacs not in PATH (run inside 'nix develop')."
  exit 0
fi

if [ -z "${ORG_MODE_SRC:-}" ]; then
  echo "Warning: ORG_MODE_SRC not set. Run inside 'nix develop' for full support."
fi

run_benchmarks() {
  emacs -Q --batch \
    -L "$PROJECT_DIR" \
    ${ORG_MODE_SRC:+-L} ${ORG_MODE_SRC:+"$ORG_LISP"} \
    -l "$SCRIPT_DIR/bench.el" \
    >"$RESULTS"
  echo "Benchmark results written to $RESULTS"
}

if [ "${1:-}" = "update" ]; then
  run_benchmarks
  cp "$RESULTS" "$BASELINE"
  echo "Baseline updated: $BASELINE"
  exit 0
fi

# Run benchmarks
run_benchmarks

if [ ! -f "$BASELINE" ]; then
  echo "No baseline found. Run '$0 update' to create one."
  exit 1
fi

# Compare results to baseline
# Uses Emacs to parse JSON and compare (avoids jq dependency)
emacs -Q --batch --eval "
(progn
  (require 'json)
  (let* ((baseline (json-read-file \"$BASELINE\"))
         (current  (json-read-file \"$RESULTS\"))
         (base-benchmarks (cdr (assq 'benchmarks baseline)))
         (cur-benchmarks  (cdr (assq 'benchmarks current)))
         (threshold $THRESHOLD)
         (failed nil))
    (dolist (bench cur-benchmarks)
      (let* ((name (car bench))
             (cur-time (cdr (assq 'time_per_run (cdr bench))))
             (base-entry (assoc name base-benchmarks))
             (base-time (and base-entry
                             (cdr (assq 'time_per_run (cdr base-entry))))))
        (when (and base-time (> base-time 0))
          (let ((ratio (/ cur-time base-time)))
            (message \"%-30s baseline=%.6f  current=%.6f  ratio=%.2f %s\"
                     name base-time cur-time ratio
                     (if (> ratio threshold) \"REGRESSION\" \"ok\"))
            (when (> ratio threshold)
              (setq failed t))))))
    (when failed
      (message \"\\nPerformance regression detected (threshold: %.0f%%)\"
               (* (1- threshold) 100))
      (kill-emacs 1))
    (message \"\\nAll benchmarks within threshold.\")))"
