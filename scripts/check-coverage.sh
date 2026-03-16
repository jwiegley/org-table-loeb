#!/usr/bin/env bash
# Check that code coverage meets a minimum threshold.
# Generates coverage if no report exists, then checks the percentage.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
COVERAGE_DIR="$PROJECT_DIR/coverage"
LCOV_FILE="$COVERAGE_DIR/lcov.info"
THRESHOLD=60  # Minimum line coverage percentage

# Generate coverage report if it doesn't exist
if [ ! -f "$LCOV_FILE" ]; then
  "$SCRIPT_DIR/run-coverage.sh"
fi

if [ ! -f "$LCOV_FILE" ]; then
  echo "Could not generate coverage report."
  exit 1
fi

# Parse lcov.info for line coverage
total=$(grep -c "^DA:" "$LCOV_FILE" 2>/dev/null || echo 0)
hit=$(grep "^DA:" "$LCOV_FILE" 2>/dev/null | grep -cv ",0$" || echo 0)

if [ "$total" -eq 0 ]; then
  echo "No coverage data found."
  exit 1
fi

pct=$((hit * 100 / total))
echo "Line coverage: $hit/$total ($pct%)"

if [ "$pct" -lt "$THRESHOLD" ]; then
  echo "FAIL: Coverage $pct% is below threshold $THRESHOLD%"
  exit 1
fi

echo "OK: Coverage $pct% meets threshold $THRESHOLD%"
