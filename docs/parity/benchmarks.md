# Benchmarks: classic engine versus loeb engine

`scripts/bench-engines.sh /path/to/org-mode [OUTPUT.json]` times both engines
on the same buffers through `org-table-recalculate`, so buffer parsing,
storing and realignment are included for both.  Each figure is the best of
five runs (three for the largest table) on a fresh buffer, with a garbage
collection before each run.  For the last four cases the formulas read
fields that are computed later: the table is recalculated until it stops
changing, which is what a user has to do, and the number of passes is
shown.  The script checks that both engines end with the same table and
exits non-zero otherwise.

Measured on 2026-12-29: Emacs 31.1.50, Org fork `fe5791b9e`, Apple silicon.
The raw numbers are in `benchmark-engines.json`.

## Byte-compiled (how Org is installed)

| Case | Classic (ms) | Loeb (ms) | Speedup | Passes classic/loeb |
|------|-------------:|----------:|--------:|:-------------------:|
| column formula, 10 lines | 1.33 | 1.20 | 1.11x | 1/1 |
| column formula, 100 lines | 8.80 | 7.51 | 1.17x | 1/1 |
| column formula, 1000 lines | 85.25 | 73.75 | 1.16x | 1/1 |
| two dependent columns, 100 lines | 12.83 | 10.33 | 1.24x | 1/1 |
| Lisp column formula, 100 lines | 10.73 | 9.62 | 1.11x | 1/1 |
| running total (reads line above), 100 lines | 10.41 | 9.17 | 1.14x | 1/1 |
| column sums over 100 lines | 7.78 | 6.37 | 1.22x | 1/1 |
| share of total (range in every line), 100 lines | 60.48 | 32.27 | 1.87x | 1/1 |
| remote reference in every line, 100 lines | 53.80 | 21.09 | 2.55x | 1/1 |
| marked table with names, 100 lines | 9.66 | 8.41 | 1.15x | 1/1 |
| durations, 100 lines | 16.00 | 12.54 | 1.28x | 1/1 |
| columns in reverse order, 100 lines | 64.69 | 24.29 | 2.66x | 4/2 |
| chain of 8 columns in reverse order, 50 lines | 174.27 | 24.79 | 7.03x | 9/2 |
| totals used by lines above, 100 lines | 58.59 | 30.27 | 1.94x | 3/2 |
| field formulas chained upwards, 60 fields | 326.18 | 7.95 | 41.04x | 59/2 |

The loeb engine is faster in all 15 cases.  Where every formula only reads
plain fields, the gain is 1.1x to 1.3x and comes from reading the table
once instead of moving point for every reference.  Ranges and remote
references in every line gain 1.9x to 2.6x, because a remote reference is
looked up once per recalculation and ranges are read from memory.  Tables
with forward references gain 1.9x to 41x, because the loeb engine needs
one pass (plus the pass that confirms stability) where the classic engine
needs one pass per link of the longest dependency chain.

## Loaded from source, not compiled

| Case | Classic (ms) | Loeb (ms) | Speedup | Passes classic/loeb |
|------|-------------:|----------:|--------:|:-------------------:|
| column formula, 10 lines | 2.78 | 3.63 | 0.77x | 1/1 |
| column formula, 100 lines | 20.42 | 27.46 | 0.74x | 1/1 |
| column formula, 1000 lines | 242.87 | 341.43 | 0.71x | 1/1 |
| two dependent columns, 100 lines | 26.70 | 42.25 | 0.63x | 1/1 |
| Lisp column formula, 100 lines | 23.93 | 39.31 | 0.61x | 1/1 |
| running total (reads line above), 100 lines | 22.42 | 31.91 | 0.70x | 1/1 |
| column sums over 100 lines | 20.37 | 17.33 | 1.18x | 1/1 |
| share of total (range in every line), 100 lines | 98.42 | 66.38 | 1.48x | 1/1 |
| remote reference in every line, 100 lines | 91.33 | 55.03 | 1.66x | 1/1 |
| marked table with names, 100 lines | 21.42 | 28.27 | 0.76x | 1/1 |
| durations, 100 lines | 30.79 | 43.07 | 0.71x | 1/1 |
| columns in reverse order, 100 lines | 158.88 | 140.11 | 1.13x | 4/2 |
| chain of 8 columns in reverse order, 50 lines | 344.49 | 154.46 | 2.23x | 9/2 |
| totals used by lines above, 100 lines | 107.57 | 129.86 | 0.83x | 3/2 |
| field formulas chained upwards, 60 fields | 949.93 | 35.11 | 27.06x | 59/2 |

This is not a configuration users run, and it is reported for
completeness: with both engines interpreted, the loeb engine is slower in
9 of the 15 cases (0.61x to 0.83x) and faster in 6.  The dependency
bookkeeping of the loeb engine is Lisp code which the interpreter runs
about four times slower than the byte-code, while the classic engine
spends most of its time in C primitives (`re-search-forward`,
`forward-line`) which are not affected.  `BENCH_INTERPRETED=1
scripts/bench-engines.sh` reproduces these figures.

## Regression check

`scripts/check-perf.sh` (run by the pre-commit hook) times
`org-table-loeb-recalculate` on list tables and compares with
`benchmark-baseline.json`.
