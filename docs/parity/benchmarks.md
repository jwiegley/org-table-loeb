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
| column formula, 10 lines | 1.43 | 1.25 | 1.14x | 1/1 |
| column formula, 100 lines | 8.90 | 7.78 | 1.14x | 1/1 |
| column formula, 1000 lines | 89.97 | 75.35 | 1.19x | 1/1 |
| two dependent columns, 100 lines | 13.46 | 10.55 | 1.28x | 1/1 |
| Lisp column formula, 100 lines | 11.16 | 9.39 | 1.19x | 1/1 |
| running total (reads line above), 100 lines | 11.36 | 9.02 | 1.26x | 1/1 |
| column sums over 100 lines | 7.88 | 6.48 | 1.22x | 1/1 |
| share of total (range in every line), 100 lines | 62.12 | 33.05 | 1.88x | 1/1 |
| remote reference in every line, 100 lines | 56.36 | 21.67 | 2.60x | 1/1 |
| marked table with names, 100 lines | 9.98 | 8.18 | 1.22x | 1/1 |
| durations, 100 lines | 16.22 | 12.26 | 1.32x | 1/1 |
| columns in reverse order, 100 lines | 65.49 | 25.64 | 2.55x | 4/2 |
| chain of 8 columns in reverse order, 50 lines | 187.63 | 26.18 | 7.17x | 9/2 |
| totals used by lines above, 100 lines | 63.02 | 32.25 | 1.95x | 3/2 |
| field formulas chained upwards, 60 fields | 362.75 | 8.71 | 41.66x | 59/2 |

The loeb engine is faster in all 15 cases.  Where every formula only reads
plain fields, the gain is 1.1x to 1.3x and comes from reading the table
once instead of moving point for every reference.  Ranges and remote
references in every line gain 1.9x to 2.6x, because a remote reference is
looked up once per recalculation and ranges are read from memory.  Tables
with forward references gain 1.9x to 42x, because the loeb engine needs
one pass (plus the pass that confirms stability) where the classic engine
needs one pass per link of the longest dependency chain.

## Loaded from source, not compiled

| Case | Classic (ms) | Loeb (ms) | Speedup | Passes classic/loeb |
|------|-------------:|----------:|--------:|:-------------------:|
| column formula, 10 lines | 2.93 | 2.94 | 1.00x | 1/1 |
| column formula, 100 lines | 21.74 | 20.95 | 1.04x | 1/1 |
| column formula, 1000 lines | 286.73 | 270.40 | 1.06x | 1/1 |
| two dependent columns, 100 lines | 30.94 | 29.78 | 1.04x | 1/1 |
| Lisp column formula, 100 lines | 25.85 | 26.50 | 0.98x | 1/1 |
| running total (reads line above), 100 lines | 24.73 | 25.65 | 0.96x | 1/1 |
| column sums over 100 lines | 23.19 | 18.28 | 1.27x | 1/1 |
| share of total (range in every line), 100 lines | 113.41 | 65.60 | 1.73x | 1/1 |
| remote reference in every line, 100 lines | 104.03 | 44.65 | 2.33x | 1/1 |
| marked table with names, 100 lines | 24.53 | 22.59 | 1.09x | 1/1 |
| durations, 100 lines | 34.25 | 29.24 | 1.17x | 1/1 |
| columns in reverse order, 100 lines | 181.57 | 69.49 | 2.61x | 4/2 |
| chain of 8 columns in reverse order, 50 lines | 405.76 | 65.40 | 6.20x | 9/2 |
| totals used by lines above, 100 lines | 121.42 | 75.85 | 1.60x | 3/2 |
| field formulas chained upwards, 60 fields | 1071.08 | 27.13 | 39.49x | 59/2 |

This is not a configuration users run, and it is reported for
completeness.  With both engines interpreted the simplest cases are at
parity: in this run 2 of the 15 cases measured below 1.00x, the lowest at
0.96x, and which cases fall below 1.00x changes from run to run.  The
bookkeeping of the loeb engine is Lisp code which the interpreter runs
several times slower than byte-code, while the classic engine spends most
of its time in C primitives which are not affected.
`BENCH_INTERPRETED=1 scripts/bench-engines.sh` reproduces these figures.

## Regression check

`scripts/check-perf.sh` (run by the pre-commit hook) times
`org-table-loeb-recalculate` on list tables and compares with
`benchmark-baseline.json`.
