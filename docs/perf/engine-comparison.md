# Classic and loeb engines: seconds and allocation

This report compares whole-table recalculation with the classic engine
(`org-table-recalculate` of Org) and with the loeb engine
(`org-table-loeb.el`) on 47 tables, in wall-clock seconds and in memory
allocated.  The suite was run three times (`run1.jsonl`, `run2.jsonl`,
`run3.jsonl`); the tables pool the three runs.  A fourth run
(`confirm.jsonl`) is compared with them under "Confirming run".

All ratios are **loeb divided by classic**: below 1 the loeb engine
needs less.  "Classic" is the measurement which reaches the final
table: `org-table-iterate` where one pass does not, one pass otherwise.

## Verdict

The loeb engine was faster than the classic engine in all 47 cases.  It
allocated fewer cons cells in 27 cases and more in 20, by 0.4% to 11%.

| Workload | Cases | Classic passes | Seconds, loeb / classic | Cons cells, loeb / classic | Verdict |
|----------|------:|---------------:|------------------------:|---------------------------:|---------|
| Independent column formulas (Calc and Lisp) | 8 | 1 | 0.715 to 0.919 | 1.00 to 1.07 | Loeb 8% to 28% less time; 0.4% to 7.5% more cons cells in all 8 |
| Field and range formulas | 4 | 1 | 0.572 to 0.765 | 0.934 to 0.95 | Loeb faster and allocates less |
| Backward dependencies (dependent columns, running total, chains in dependency order) | 9 | 1 | 0.655 to 0.927 | 0.93 to 1.11 | Loeb faster in all 9; more cons cells in 8, up to 11% |
| Forward chains, 2 to 100 hops | 15 | 3 to 101 | 0.00723 to 0.401 | 0.00718 to 0.305 | Loeb far faster and allocates far less; the gap grows with the depth |
| Fan-in, final after one pass (sums over computed fields, range in every line) | 4 | 1 | 0.532 to 0.779 | 0.597 to 1.03 | Loeb faster; 3% more cons cells for the two sums, 40% fewer for the range in every line |
| Fan-in, totals read from above | 3 | 3 | 0.194 to 0.247 | 0.20 to 0.204 | Loeb needs a fifth to a quarter of the time and a fifth of the cons cells |
| Remote references | 2 | 1 | 0.333 to 0.394 | 0.576 to 0.581 | Loeb faster and allocates less |
| Marked table with names, durations | 2 | 1 | 0.816 to 0.877 | 1.04 | Loeb faster; 4% more cons cells |

Where the loeb engine loses:

- **Cons cells, single pass.**  In 20 of the 29 cases which the classic
  engine finishes in one pass, loeb allocates more cons cells: between
  0.4% (`col-lisp-1000`) and 11.3% (`chain-back-5`, 25,890 against
  23,269).  The other counters of these cases are in the last table.
- **Time.**  In no case.  The closest are `running-100` and
  `col-lisp-100`, where loeb needs about 92% of the classic time.

Where it wins most: every table in which a formula reads a field which
the classic engine computes later.  One classic pass leaves such a table
unfinished, and `org-table-iterate` recalculates the whole table once
per link of the chain plus one pass to see that nothing changed.  The
loeb engine computes each field once, in one invocation:

| Chain | Classic passes | Classic, s | Loeb, s | Seconds, loeb / classic | Cons cells, loeb / classic |
|-------|---------------:|-----------:|--------:|------------------------:|---------------------------:|
| 2 columns, 20 lines | 3 | 0.0065 | 0.0017 | 0.259 | 0.301 |
| 10 columns, 20 lines | 11 | 0.0938 | 0.0057 | 0.0604 | 0.0825 |
| 25 columns, 20 lines | 26 | 0.7332 | 0.0150 | 0.0205 | 0.0336 |
| 50 columns, 20 lines | 51 | 3.6940 | 0.0356 | 0.00963 | 0.0158 |
| 10 columns, 1000 lines | 11 | 7.1416 | 0.2567 | 0.0359 | 0.0838 |
| 100 chained fields | 101 | 0.7624 | 0.0055 | 0.00723 | 0.00718 |

In these cases one classic pass costs about as much as the loeb
recalculation (for 50 columns, 0.0521 s against 0.0356 s) but does not
give the final table.  The gain comes from one pass in place of 51, not
from a faster pass.

Garbage collection follows allocation.  Among the single-pass cases only
`share-1000` triggered collections in every run (32 for classic, 8 for
loeb); `remote-1000` triggered one for classic in some runs.  Classic
iteration triggered up to 19 (`chain-fwd-50`); loeb triggered none in
any forward case.

## Confirming run

After the tables below were produced the whole suite was run a fourth
time on the same machine (load average at the start of a case between
1.03 and 2.67; 4 cases repeated because of the spread, none above the
limit at the end).  For every case the table gives the ratio reported
here with its turn-by-turn range, and the ratio of the confirming run.

- Same direction (loeb faster) in 47 of 47 cases.
- Ratio of the confirming run inside the reported range in 47 of 47.
- Loeb table equal to the classic final table, and stable, in 47 of 47.
- Allocation counters identical in 45 of 47; `share-1000` and
  `remote-1000` differ in the classic engine as described under
  "Method".

| Case | Reported loeb / classic | Confirming run | Same direction | Within range | Same counters |
|------|------------------------:|---------------:|:--------------:|:------------:|:-------------:|
| `col-calc-10` | 0.919 (0.879-0.972) | 0.917 | yes | yes | yes |
| `col-calc-100` | 0.861 (0.829-0.911) | 0.864 | yes | yes | yes |
| `col-calc-1000` | 0.866 (0.826-0.902) | 0.86 | yes | yes | yes |
| `col-calc-5000` | 0.868 (0.814-0.9) | 0.866 | yes | yes | yes |
| `col-wide-100` | 0.715 (0.67-0.735) | 0.711 | yes | yes | yes |
| `col-lisp-100` | 0.919 (0.869-1) | 0.916 | yes | yes | yes |
| `col-lisp-1000` | 0.915 (0.885-0.956) | 0.91 | yes | yes | yes |
| `col-lisp-string-100` | 0.888 (0.87-0.922) | 0.888 | yes | yes | yes |
| `field-100` | 0.727 (0.692-0.774) | 0.729 | yes | yes | yes |
| `range-100` | 0.765 (0.709-0.794) | 0.76 | yes | yes | yes |
| `range-1000` | 0.572 (0.557-0.62) | 0.575 | yes | yes | yes |
| `range-2d-100` | 0.674 (0.652-0.688) | 0.671 | yes | yes | yes |
| `dep2-100` | 0.826 (0.765-0.854) | 0.825 | yes | yes | yes |
| `running-100` | 0.927 (0.885-0.996) | 0.927 | yes | yes | yes |
| `dep2-1000` | 0.824 (0.73-0.853) | 0.823 | yes | yes | yes |
| `running-1000` | 0.899 (0.84-0.933) | 0.896 | yes | yes | yes |
| `chain-back-2` | 0.844 (0.788-0.889) | 0.837 | yes | yes | yes |
| `chain-back-5` | 0.793 (0.757-0.849) | 0.792 | yes | yes | yes |
| `chain-back-10` | 0.75 (0.709-0.772) | 0.753 | yes | yes | yes |
| `chain-back-25` | 0.695 (0.668-0.749) | 0.701 | yes | yes | yes |
| `chain-back-50` | 0.655 (0.63-0.688) | 0.654 | yes | yes | yes |
| `chain-fwd-2` | 0.259 (0.245-0.279) | 0.258 | yes | yes | yes |
| `chain-fwd-5` | 0.116 (0.11-0.121) | 0.115 | yes | yes | yes |
| `chain-fwd-10` | 0.0604 (0.0527-0.0627) | 0.0597 | yes | yes | yes |
| `chain-fwd-25` | 0.0205 (0.0198-0.0211) | 0.0208 | yes | yes | yes |
| `chain-fwd-50` | 0.00963 (0.00905-0.00999) | 0.00961 | yes | yes | yes |
| `chain-fwd-10-200` | 0.0496 (0.0474-0.0525) | 0.0503 | yes | yes | yes |
| `chain-fwd-10-1000` | 0.0359 (0.0337-0.0424) | 0.0355 | yes | yes | yes |
| `running-seed-100` | 0.259 (0.245-0.266) | 0.258 | yes | yes | yes |
| `running-seed-1000` | 0.248 (0.222-0.262) | 0.247 | yes | yes | yes |
| `field-chain-2` | 0.401 (0.341-0.419) | 0.363 | yes | yes | yes |
| `field-chain-5` | 0.184 (0.161-0.197) | 0.174 | yes | yes | yes |
| `field-chain-10` | 0.0968 (0.0893-0.102) | 0.0905 | yes | yes | yes |
| `field-chain-25` | 0.0341 (0.033-0.0372) | 0.0332 | yes | yes | yes |
| `field-chain-50` | 0.0148 (0.0138-0.0164) | 0.015 | yes | yes | yes |
| `field-chain-100` | 0.00723 (0.00696-0.00754) | 0.00727 | yes | yes | yes |
| `sum-computed-100` | 0.773 (0.704-0.813) | 0.763 | yes | yes | yes |
| `share-100` | 0.532 (0.509-0.557) | 0.536 | yes | yes | yes |
| `totals-above-100` | 0.247 (0.237-0.257) | 0.246 | yes | yes | yes |
| `sum-computed-1000` | 0.779 (0.706-0.802) | 0.788 | yes | yes | yes |
| `share-1000` | 0.745 (0.716-0.827) | 0.75 | yes | yes | NO |
| `totals-above-1000` | 0.194 (0.181-0.204) | 0.197 | yes | yes | yes |
| `two-level-100` | 0.244 (0.232-0.256) | 0.243 | yes | yes | yes |
| `remote-100` | 0.394 (0.378-0.411) | 0.398 | yes | yes | yes |
| `remote-1000` | 0.333 (0.314-0.365) | 0.332 | yes | yes | NO |
| `marked-100` | 0.877 (0.818-0.898) | 0.867 | yes | yes | yes |
| `durations-100` | 0.816 (0.776-0.846) | 0.815 | yes | yes | yes |

47 cases: same direction 47, within the reported range 47, same allocation counters 45, loeb table equal to the classic final table and stable 47.

## Correctness of the comparison

In all 47 cases, in every run, the table computed by the loeb engine is
the same text as the final table of the classic engine, and a second
loeb recalculation leaves it unchanged.  In all 18 forward cases one
classic pass does not give the final table.  No case signalled an error
or reached the time limit.

## Method

- Machine: Apple M5 Ultra, 36 cores, macOS (Darwin arm64), host `titan`.
- GNU Emacs 31.1.50, `emacs -Q --batch`, one Emacs process per case.
- Org 9.8.7 development tree at commit `fe5791b9e`, and
  `org-table-loeb.el` at commit `26f6424`, both byte-compiled.
- A run is the whole of `org-table-recalculate` with argument `all` (or
  of `org-table-iterate` with a limit of 100000 passes) on a fresh
  buffer: reading the table, computing, storing and aligning.  Before
  each run `garbage-collect` is called; `gc-cons-threshold` is the
  default of `emacs -Q` for both engines.
- A timed sample is one run, or the mean of as many runs as together
  last 0.02 s (up to 48 here): a recalculation of half a millisecond
  cannot be timed alone.
- After two runs which are not counted, the measurements of a case take
  turns (classic, then loeb), 25 turns for the shortest cases and 5 for
  the longest, so that a slow moment of the machine falls on both
  engines.  The tables give the median of all samples with the fastest
  and the slowest; the range of a ratio is that of the ratio taken turn
  by turn.
- **Disturbed measurements are repeated, not reported.**  When the
  samples of one measurement are spread by more than 15% of their
  median, all runs of the case are made again, up to 6 times.  This
  happened for 17 of the 141 case results; none was still above the
  limit at the end.
- The machine was not idle.  The script waits up to 10 minutes for a
  one-minute load average below 8 before each case; the load at the
  start of a case was between 1.15 and 7.9, except for three cases of
  the first run which started after the wait at 8.5, 14.2 and 16.7
  (`running-seed-1000`, `chain-fwd-10-1000`, `field-100`).  Their
  samples passed the spread check, and their ratios agree with the two
  other runs.  The load is recorded with every case in the result
  files.
- Allocation is the difference of `memory-use-counts` around one run;
  collections and their time are the differences of `gcs-done` and
  `gc-elapsed`.  Allocation is the same in the three runs except in two
  cases, where the classic engine differs by one cons cell and one
  float (`remote-1000`) or by at most 94 string characters and two
  strings (`share-1000`).
- The loeb engine runs with its defaults
  (`org-table-loeb-resolve-forward-references` and
  `org-table-loeb-allow-cycles` both non-nil).

To reproduce:

```bash
scripts/bench-perf.sh /path/to/org-mode run1.jsonl
emacs -Q --batch -L /path/to/org-mode/lisp -L . -l scripts/bench-perf.el \
      --eval '(bench-perf-report "run1.jsonl")'
emacs -Q --batch -L /path/to/org-mode/lisp -L . -l scripts/bench-perf.el \
      --eval '(bench-perf-confirm "confirm.jsonl" "run1.jsonl")'
```

The tables are in `bench-perf--cases` of `scripts/bench-perf.el`.  A
third argument of `bench-perf.sh` is a regexp selecting cases.

## Results

3 result files, 47 cases.  One-minute load average at the start of a case: 1.15 to 16.68.  Cases whose runs were repeated because of the spread: 17 of 141; still above the limit after the last attempt: 0.  Cases whose allocation counters differ between the files: 2.

### By workload

Ratios are loeb divided by classic: below 1 loeb needs less.

| Workload | Cases | Classic passes | Seconds, loeb / classic | Cons cells, loeb / classic | Loeb slower in | Loeb more cons cells in |
|----------|------:|---------------:|------------------------:|---------------------------:|---------------:|------------------------:|
| independent | 8 | 1 | 0.715 to 0.919 | 1 to 1.07 | 0 | 8 |
| field and range | 4 | 1 | 0.572 to 0.765 | 0.934 to 0.95 | 0 | 0 |
| backward | 9 | 1 | 0.655 to 0.927 | 0.93 to 1.11 | 0 | 8 |
| forward chain, classic has to iterate | 15 | 3 to 101 | 0.00723 to 0.401 | 0.00718 to 0.305 | 0 | 0 |
| fan-in | 4 | 1 | 0.532 to 0.779 | 0.597 to 1.03 | 0 | 2 |
| fan-in, classic has to iterate | 3 | 3 | 0.194 to 0.247 | 0.2 to 0.204 | 0 | 0 |
| remote | 2 | 1 | 0.333 to 0.394 | 0.576 to 0.581 | 0 | 0 |
| other | 2 | 1 | 0.816 to 0.877 | 1.04 to 1.04 | 0 | 2 |

### Seconds

Median of all runs, with the fastest and the slowest run.  The
ratio is loeb divided by the classic measurement which reaches the
final table (`org-table-iterate` when one pass does not): below 1
loeb is faster.  Its range is that of the ratio taken turn by turn.

| Case | Classic, one pass | Final? | Classic, iterate | Passes | Loeb, once | Loeb / classic | Same table |
|------|------------------:|:------:|-----------------:|-------:|-----------:|---------------:|:----------:|
| `col-calc-10` one Calc column formula, 10 lines | 0.0011 (0.0010-0.0012) | yes | - | 1 | 0.0010 (0.0009-0.0012) | 0.919 (0.879-0.972) | yes |
| `col-calc-100` one Calc column formula, 100 lines | 0.0072 (0.0069-0.0081) | yes | - | 1 | 0.0062 (0.0059-0.0071) | 0.861 (0.829-0.911) | yes |
| `col-calc-1000` one Calc column formula, 1000 lines | 0.0747 (0.0674-0.0777) | yes | - | 1 | 0.0647 (0.0579-0.0671) | 0.866 (0.826-0.902) | yes |
| `col-calc-5000` one Calc column formula, 5000 lines | 0.3862 (0.3494-0.4247) | yes | - | 1 | 0.3354 (0.3026-0.3577) | 0.868 (0.814-0.9) | yes |
| `col-wide-100` 8 Calc column formulas reading column 1, 100 lines | 0.0292 (0.0272-0.0309) | yes | - | 1 | 0.0208 (0.0192-0.0217) | 0.715 (0.67-0.735) | yes |
| `col-lisp-100` one Lisp column formula, 100 lines | 0.0066 (0.0062-0.0069) | yes | - | 1 | 0.0061 (0.0057-0.0066) | 0.919 (0.869-1) | yes |
| `col-lisp-1000` one Lisp column formula, 1000 lines | 0.0647 (0.0605-0.0678) | yes | - | 1 | 0.0592 (0.0552-0.0612) | 0.915 (0.885-0.956) | yes |
| `col-lisp-string-100` Lisp column formula on strings, 100 lines | 0.0067 (0.0063-0.0073) | yes | - | 1 | 0.0060 (0.0055-0.0064) | 0.888 (0.87-0.922) | yes |
| `field-100` 100 field formulas, one per line | 0.0102 (0.0091-0.0108) | yes | - | 1 | 0.0074 (0.0067-0.0077) | 0.727 (0.692-0.774) | yes |
| `range-100` range formula @2$3..@>$3 over 100 lines | 0.0085 (0.0080-0.0091) | yes | - | 1 | 0.0065 (0.0060-0.0069) | 0.765 (0.709-0.794) | yes |
| `range-1000` range formula @2$3..@>$3 over 1000 lines | 0.1107 (0.1011-0.1190) | yes | - | 1 | 0.0634 (0.0609-0.0683) | 0.572 (0.557-0.62) | yes |
| `range-2d-100` range formula @2$3..@>$4 over 100 lines, 200 fields | 0.0125 (0.0117-0.0129) | yes | - | 1 | 0.0084 (0.0078-0.0087) | 0.674 (0.652-0.688) | yes |
| `dep2-100` second column reads the first computed one, 100 lines | 0.0106 (0.0098-0.0108) | yes | - | 1 | 0.0087 (0.0081-0.0089) | 0.826 (0.765-0.854) | yes |
| `running-100` running total reading the line above, 100 lines | 0.0083 (0.0077-0.0087) | yes | - | 1 | 0.0077 (0.0071-0.0080) | 0.927 (0.885-0.996) | yes |
| `dep2-1000` second column reads the first computed one, 1000 lines | 0.1023 (0.0973-0.1106) | yes | - | 1 | 0.0843 (0.0805-0.0878) | 0.824 (0.73-0.853) | yes |
| `running-1000` running total reading the line above, 1000 lines | 0.0825 (0.0783-0.0904) | yes | - | 1 | 0.0742 (0.0705-0.0811) | 0.899 (0.84-0.933) | yes |
| `chain-back-2` chain of 2 columns, computed in dependency order, 20 lines | 0.0019 (0.0018-0.0020) | yes | - | 1 | 0.0016 (0.0015-0.0017) | 0.844 (0.788-0.889) | yes |
| `chain-back-5` chain of 5 columns, computed in dependency order, 20 lines | 0.0037 (0.0035-0.0039) | yes | - | 1 | 0.0029 (0.0027-0.0031) | 0.793 (0.757-0.849) | yes |
| `chain-back-10` chain of 10 columns, computed in dependency order, 20 lines | 0.0072 (0.0068-0.0075) | yes | - | 1 | 0.0054 (0.0051-0.0056) | 0.75 (0.709-0.772) | yes |
| `chain-back-25` chain of 25 columns, computed in dependency order, 20 lines | 0.0202 (0.0192-0.0210) | yes | - | 1 | 0.0141 (0.0134-0.0147) | 0.695 (0.668-0.749) | yes |
| `chain-back-50` chain of 50 columns, computed in dependency order, 20 lines | 0.0523 (0.0490-0.0533) | yes | - | 1 | 0.0342 (0.0320-0.0349) | 0.655 (0.63-0.688) | yes |
| `chain-fwd-2` chain of 2 columns, computed against dependency order, 20 lines | 0.0021 (0.0019-0.0022) | no | 0.0065 (0.0061-0.0070) | 3 | 0.0017 (0.0016-0.0018) | 0.259 (0.245-0.279) | yes |
| `chain-fwd-5` chain of 5 columns, computed against dependency order, 20 lines | 0.0038 (0.0036-0.0040) | no | 0.0259 (0.0241-0.0268) | 6 | 0.0030 (0.0028-0.0031) | 0.116 (0.11-0.121) | yes |
| `chain-fwd-10` chain of 10 columns, computed against dependency order, 20 lines | 0.0073 (0.0068-0.0077) | no | 0.0938 (0.0884-0.1017) | 11 | 0.0057 (0.0053-0.0060) | 0.0604 (0.0527-0.0627) | yes |
| `chain-fwd-25` chain of 25 columns, computed against dependency order, 20 lines | 0.0209 (0.0199-0.0214) | no | 0.7332 (0.6542-0.7723) | 26 | 0.0150 (0.0137-0.0154) | 0.0205 (0.0198-0.0211) | yes |
| `chain-fwd-50` chain of 50 columns, computed against dependency order, 20 lines | 0.0521 (0.0483-0.0540) | no | 3.6940 (3.4143-3.8942) | 51 | 0.0356 (0.0321-0.0366) | 0.00963 (0.00905-0.00999) | yes |
| `chain-fwd-10-200` chain of 10 columns against dependency order, 200 lines | 0.0689 (0.0642-0.0709) | no | 1.0304 (0.9332-1.0884) | 11 | 0.0511 (0.0465-0.0523) | 0.0496 (0.0474-0.0525) | yes |
| `chain-fwd-10-1000` chain of 10 columns against dependency order, 1000 lines | 0.3331 (0.3188-0.3532) | no | 7.1416 (6.4718-7.7556) | 11 | 0.2567 (0.2422-0.2742) | 0.0359 (0.0337-0.0424) | yes |
| `running-seed-100` running total started by a field formula, 100 lines | 0.0088 (0.0079-0.0091) | no | 0.0307 (0.0278-0.0318) | 3 | 0.0080 (0.0071-0.0083) | 0.259 (0.245-0.266) | yes |
| `running-seed-1000` running total started by a field formula, 1000 lines | 0.0879 (0.0807-0.0898) | no | 0.3109 (0.2862-0.3520) | 3 | 0.0772 (0.0706-0.0785) | 0.248 (0.222-0.262) | yes |
| `field-chain-2` chain of 2 field formulas against dependency order | 0.0005 (0.0004-0.0006) | no | 0.0013 (0.0011-0.0014) | 3 | 0.0005 (0.0004-0.0006) | 0.401 (0.341-0.419) | yes |
| `field-chain-5` chain of 5 field formulas against dependency order | 0.0007 (0.0006-0.0007) | no | 0.0035 (0.0033-0.0039) | 6 | 0.0006 (0.0006-0.0007) | 0.184 (0.161-0.197) | yes |
| `field-chain-10` chain of 10 field formulas against dependency order | 0.0010 (0.0008-0.0010) | no | 0.0099 (0.0090-0.0103) | 11 | 0.0010 (0.0008-0.0010) | 0.0968 (0.0893-0.102) | yes |
| `field-chain-25` chain of 25 field formulas against dependency order | 0.0018 (0.0016-0.0020) | no | 0.0487 (0.0456-0.0507) | 26 | 0.0017 (0.0015-0.0018) | 0.0341 (0.033-0.0372) | yes |
| `field-chain-50` chain of 50 field formulas against dependency order | 0.0032 (0.0029-0.0034) | no | 0.1953 (0.1774-0.2188) | 51 | 0.0029 (0.0026-0.0031) | 0.0148 (0.0138-0.0164) | yes |
| `field-chain-100` chain of 100 field formulas against dependency order | 0.0059 (0.0057-0.0066) | no | 0.7624 (0.7450-0.8714) | 101 | 0.0055 (0.0053-0.0062) | 0.00723 (0.00696-0.00754) | yes |
| `sum-computed-100` sums over 100 computed fields | 0.0116 (0.0112-0.0129) | yes | - | 1 | 0.0089 (0.0086-0.0099) | 0.773 (0.704-0.813) | yes |
| `share-100` range over 100 fields in every line | 0.0495 (0.0478-0.0527) | yes | - | 1 | 0.0264 (0.0254-0.0278) | 0.532 (0.509-0.557) | yes |
| `totals-above-100` 100 lines read totals computed below them | 0.0142 (0.0140-0.0154) | no | 0.0450 (0.0442-0.0482) | 3 | 0.0111 (0.0109-0.0119) | 0.247 (0.237-0.257) | yes |
| `sum-computed-1000` sums over 1000 computed fields | 0.1236 (0.1176-0.1437) | yes | - | 1 | 0.0963 (0.0927-0.1018) | 0.779 (0.706-0.802) | yes |
| `share-1000` range over 1000 fields in every line | 8.5870 (7.8235-9.8597) | yes | - | 1 | 6.3968 (5.8916-8.0712) | 0.745 (0.716-0.827) | yes |
| `totals-above-1000` 1000 lines read totals computed below them | 0.1744 (0.1701-0.1967) | no | 0.5930 (0.5539-0.6580) | 3 | 0.1151 (0.1107-0.1217) | 0.194 (0.181-0.204) | yes |
| `two-level-100` sum of 100 shares of a total computed below them | 0.0102 (0.0100-0.0112) | no | 0.0341 (0.0336-0.0374) | 3 | 0.0083 (0.0081-0.0091) | 0.244 (0.232-0.256) | yes |
| `remote-100` remote field and remote range in every line, 100 lines | 0.0431 (0.0416-0.0464) | yes | - | 1 | 0.0170 (0.0166-0.0183) | 0.394 (0.378-0.411) | yes |
| `remote-1000` remote field and remote range in every line, 1000 lines | 0.5085 (0.4911-0.5584) | yes | - | 1 | 0.1694 (0.1620-0.1976) | 0.333 (0.314-0.365) | yes |
| `marked-100` marked table with column and parameter names, 100 lines | 0.0078 (0.0076-0.0087) | yes | - | 1 | 0.0068 (0.0066-0.0076) | 0.877 (0.818-0.898) | yes |
| `durations-100` duration formulas, 100 lines | 0.0121 (0.0117-0.0132) | yes | - | 1 | 0.0099 (0.0096-0.0109) | 0.816 (0.776-0.846) | yes |

### Cons cells and garbage collection

Classic is the measurement which reaches the final table.  The
ratio is loeb divided by classic: below 1 loeb allocates less.

| Case | Classic conses | Loeb conses | Loeb / classic | Classic GCs | Loeb GCs | Classic GC s | Loeb GC s |
|------|---------------:|------------:|---------------:|------------:|---------:|-------------:|----------:|
| `col-calc-10` | 6673 | 7000 | 1.05 | 0 | 0 | 0.0000 | 0.0000 |
| `col-calc-100` | 57159 | 59916 | 1.05 | 0 | 0 | 0.0000 | 0.0000 |
| `col-calc-1000` | 564781 | 591838 | 1.05 | 0 | 0 | 0.0000 | 0.0000 |
| `col-calc-5000` | 2831642 | 2966699 | 1.05 | 0 | 0 | 0.0000 | 0.0000 |
| `col-wide-100` | 180727 | 194199 | 1.07 | 0 | 0 | 0.0000 | 0.0000 |
| `col-lisp-100` | 52159 | 52418 | 1 | 0 | 0 | 0.0000 | 0.0000 |
| `col-lisp-1000` | 514781 | 516840 | 1 | 0 | 0 | 0.0000 | 0.0000 |
| `col-lisp-string-100` | 51505 | 52564 | 1.02 | 0 | 0 | 0.0000 | 0.0000 |
| `field-100` | 68644 | 64190 | 0.935 | 0 | 0 | 0.0000 | 0.0000 |
| `range-100` | 63889 | 60720 | 0.95 | 0 | 0 | 0.0000 | 0.0000 |
| `range-1000` | 631811 | 599842 | 0.949 | 0 | 0 | 0.0000 | 0.0000 |
| `range-2d-100` | 83485 | 78012 | 0.934 | 0 | 0 | 0.0000 | 0.0000 |
| `dep2-100` | 70326 | 75798 | 1.08 | 0 | 0 | 0.0000 | 0.0000 |
| `running-100` | 60989 | 63421 | 1.04 | 0 | 0 | 0.0000 | 0.0000 |
| `dep2-1000` | 697048 | 751120 | 1.08 | 0 | 0 | 0.0000 | 0.0000 |
| `running-1000` | 604383 | 628415 | 1.04 | 0 | 0 | 0.0000 | 0.0000 |
| `chain-back-2` | 12001 | 13071 | 1.09 | 0 | 0 | 0.0000 | 0.0000 |
| `chain-back-5` | 23269 | 25890 | 1.11 | 0 | 0 | 0.0000 | 0.0000 |
| `chain-back-10` | 44841 | 49247 | 1.1 | 0 | 0 | 0.0000 | 0.0000 |
| `chain-back-25` | 112629 | 116390 | 1.03 | 0 | 0 | 0.0000 | 0.0000 |
| `chain-back-50` | 245679 | 228365 | 0.93 | 0 | 0 | 0.0000 | 0.0000 |
| `chain-fwd-2` | 43671 | 13151 | 0.301 | 0 | 0 | 0.0000 | 0.0000 |
| `chain-fwd-5` | 176605 | 26210 | 0.148 | 0 | 0 | 0.0000 | 0.0000 |
| `chain-fwd-10` | 605835 | 49997 | 0.0825 | 0 | 0 | 0.0000 | 0.0000 |
| `chain-fwd-25` | 3524739 | 118380 | 0.0336 | 4 | 0 | 0.0751 | 0.0000 |
| `chain-fwd-50` | 14729402 | 232341 | 0.0158 | 19 | 0 | 0.3706 | 0.0000 |
| `chain-fwd-10-200` | 5842475 | 465041 | 0.0796 | 4 | 0 | 0.0994 | 0.0000 |
| `chain-fwd-10-1000` | 28894980 | 2420889 | 0.0838 | 3 | 0 | 0.2850 | 0.0000 |
| `running-seed-100` | 231827 | 63614 | 0.274 | 0 | 0 | 0.0000 | 0.0000 |
| `running-seed-1000` | 2300417 | 630408 | 0.274 | 0 | 0 | 0.0000 | 0.0000 |
| `field-chain-2` | 4454 | 1358 | 0.305 | 0 | 0 | 0.0000 | 0.0000 |
| `field-chain-5` | 18130 | 2457 | 0.136 | 0 | 0 | 0.0000 | 0.0000 |
| `field-chain-10` | 64839 | 4551 | 0.0702 | 0 | 0 | 0.0000 | 0.0000 |
| `field-chain-25` | 375156 | 10070 | 0.0268 | 0 | 0 | 0.0000 | 0.0000 |
| `field-chain-50` | 1423130 | 19293 | 0.0136 | 1 | 0 | 0.0146 | 0.0000 |
| `field-chain-100` | 5540919 | 39764 | 0.00718 | 7 | 0 | 0.0919 | 0.0000 |
| `sum-computed-100` | 79941 | 81994 | 1.03 | 0 | 0 | 0.0000 | 0.0000 |
| `share-100` | 404802 | 251458 | 0.621 | 0 | 0 | 0.0000 | 0.0000 |
| `totals-above-100` | 439257 | 88858 | 0.202 | 0 | 0 | 0.0000 | 0.0000 |
| `sum-computed-1000` | 780469 | 804122 | 1.03 | 0 | 0 | 0.0000 | 0.0000 |
| `share-1000` | 32831208 | 19595440 | 0.597 | 32 | 8 | 0.6139 | 0.1731 |
| `totals-above-1000` | 4295839 | 858638 | 0.2 | 1 | 0 | 0.0356 | 0.0000 |
| `two-level-100` | 351282 | 71577 | 0.204 | 0 | 0 | 0.0000 | 0.0000 |
| `remote-100` | 286497 | 166392 | 0.581 | 0 | 0 | 0.0000 | 0.0000 |
| `remote-1000` | 2858122 | 1646326 | 0.576 | 0 | 0 | 0.0293 | 0.0000 |
| `marked-100` | 63287 | 66044 | 1.04 | 0 | 0 | 0.0000 | 0.0000 |
| `durations-100` | 72896 | 75670 | 1.04 | 0 | 0 | 0.0000 | 0.0000 |

### All allocation counters

Elements of `memory-use-counts`, allocated during one run.
C1 is one classic pass, CI is classic `org-table-iterate`, L is loeb.

| Case | | Conses | Floats | Vector cells | Symbols | String chars | Intervals | Strings |
|------|--|-------:|-------:|-------------:|--------:|-------------:|----------:|--------:|
| `col-calc-10` | C1 | 6673 | 6 | 4903 | 0 | 24592 | 942 | 1125 |
| `col-calc-10` | L | 7000 | 6 | 5524 | 0 | 13036 | 942 | 789 |
| `col-calc-100` | C1 | 57159 | 6 | 34603 | 0 | 155093 | 8442 | 9390 |
| `col-calc-100` | L | 59916 | 6 | 38917 | 0 | 35492 | 8442 | 5724 |
| `col-calc-1000` | C1 | 564781 | 6 | 331603 | 0 | 1510854 | 83442 | 92040 |
| `col-calc-1000` | L | 591838 | 6 | 372859 | 0 | 302808 | 83442 | 55074 |
| `col-calc-5000` | C1 | 2831642 | 6 | 1651620 | 0 | 7702560 | 417446 | 459542 |
| `col-calc-5000` | L | 2966699 | 6 | 1857065 | 0 | 1629176 | 417446 | 274576 |
| `col-wide-100` | C1 | 180727 | 11 | 142079 | 0 | 1125804 | 18037 | 56468 |
| `col-wide-100` | L | 194199 | 11 | 159731 | 0 | 105826 | 18037 | 25433 |
| `col-lisp-100` | C1 | 52159 | 6 | 30103 | 0 | 99291 | 8442 | 7990 |
| `col-lisp-100` | L | 52418 | 6 | 38627 | 0 | 32354 | 8442 | 4724 |
| `col-lisp-1000` | C1 | 514781 | 6 | 286603 | 0 | 937871 | 83442 | 78040 |
| `col-lisp-1000` | L | 516840 | 6 | 369869 | 0 | 264993 | 83442 | 45074 |
| `col-lisp-string-100` | C1 | 51505 | 6 | 29270 | 0 | 109755 | 8114 | 7060 |
| `col-lisp-string-100` | L | 52564 | 6 | 37794 | 0 | 46017 | 8114 | 4586 |
| `field-100` | C1 | 68644 | 6 | 52459 | 0 | 183134 | 9242 | 12989 |
| `field-100` | L | 64190 | 6 | 40563 | 0 | 52721 | 8442 | 7522 |
| `range-100` | C1 | 63889 | 6 | 38827 | 0 | 157326 | 9842 | 9712 |
| `range-100` | L | 60720 | 6 | 38917 | 0 | 36559 | 8442 | 6044 |
| `range-1000` | C1 | 631811 | 6 | 373627 | 0 | 1535600 | 97442 | 95062 |
| `range-1000` | L | 599842 | 6 | 372859 | 0 | 312882 | 83442 | 58094 |
| `range-2d-100` | C1 | 83485 | 6 | 59310 | 0 | 296085 | 11058 | 17545 |
| `range-2d-100` | L | 78012 | 6 | 57606 | 0 | 52096 | 8658 | 9777 |
| `dep2-100` | C1 | 70326 | 6 | 50493 | 0 | 289253 | 8990 | 16312 |
| `dep2-100` | L | 75798 | 6 | 58623 | 0 | 50299 | 8990 | 9054 |
| `running-100` | C1 | 60989 | 6 | 41681 | 0 | 174138 | 8622 | 11569 |
| `running-100` | L | 63421 | 6 | 43653 | 0 | 124898 | 8622 | 10070 |
| `dep2-1000` | C1 | 697048 | 6 | 490593 | 0 | 2889009 | 89090 | 161212 |
| `dep2-1000` | L | 751120 | 6 | 569907 | 0 | 471198 | 89090 | 88254 |
| `running-1000` | C1 | 604383 | 6 | 404219 | 0 | 1734542 | 85686 | 114049 |
| `running-1000` | L | 628415 | 6 | 422433 | 0 | 1230865 | 85686 | 99050 |
| `chain-back-2` | C1 | 12001 | 5 | 10425 | 0 | 60908 | 1153 | 3044 |
| `chain-back-2` | L | 13071 | 5 | 11999 | 0 | 15629 | 1153 | 1699 |
| `chain-back-5` | C1 | 23269 | 8 | 19578 | 0 | 140768 | 2104 | 7121 |
| `chain-back-5` | L | 25890 | 8 | 23726 | 0 | 23258 | 2104 | 3891 |
| `chain-back-10` | C1 | 44841 | 13 | 34888 | 0 | 291064 | 4219 | 14322 |
| `chain-back-10` | L | 49247 | 13 | 43327 | 0 | 36613 | 4219 | 7517 |
| `chain-back-25` | C1 | 112629 | 28 | 80653 | 0 | 870349 | 10450 | 39111 |
| `chain-back-25` | L | 116390 | 28 | 101959 | 0 | 82476 | 10450 | 19056 |
| `chain-back-50` | C1 | 245679 | 53 | 156928 | 0 | 2255824 | 20975 | 90461 |
| `chain-back-50` | L | 228365 | 53 | 199683 | 0 | 156951 | 20975 | 38006 |
| `chain-fwd-2` | C1 | 12587 | 5 | 10463 | 0 | 60575 | 1355 | 3035 |
| `chain-fwd-2` | CI | 43671 | 61 | 31488 | 0 | 186062 | 5299 | 9344 |
| `chain-fwd-2` | L | 13151 | 5 | 11999 | 0 | 15629 | 1153 | 1699 |
| `chain-fwd-5` | C1 | 24437 | 8 | 19565 | 0 | 138848 | 2606 | 7091 |
| `chain-fwd-5` | CI | 176605 | 163 | 119203 | 0 | 865865 | 22204 | 44855 |
| `chain-fwd-5` | L | 26210 | 8 | 23726 | 0 | 23252 | 2104 | 3890 |
| `chain-fwd-10` | C1 | 44987 | 13 | 34735 | 0 | 284059 | 4691 | 14251 |
| `chain-fwd-10` | CI | 605835 | 373 | 390553 | 0 | 3323911 | 77337 | 171167 |
| `chain-fwd-10` | L | 49997 | 13 | 43327 | 0 | 36460 | 4279 | 7531 |
| `chain-fwd-25` | C1 | 112637 | 28 | 80245 | 0 | 830239 | 10946 | 38731 |
| `chain-fwd-25` | CI | 3524739 | 1307 | 2152763 | 0 | 24837206 | 439093 | 1193618 |
| `chain-fwd-25` | L | 118380 | 28 | 101959 | 0 | 82304 | 10590 | 19090 |
| `chain-fwd-50` | C1 | 245387 | 53 | 156095 | 0 | 2100539 | 21371 | 89531 |
| `chain-fwd-50` | CI | 14729402 | 3872 | 8255643 | 0 | 134678531 | 1700771 | 5942497 |
| `chain-fwd-50` | L | 232341 | 53 | 199683 | 0 | 156779 | 21087 | 38033 |
| `chain-fwd-10-200` | C1 | 435619 | 13 | 329940 | 0 | 2754799 | 45245 | 139893 |
| `chain-fwd-10-200` | CI | 5842475 | 2177 | 3702012 | 0 | 33077355 | 748066 | 1681516 |
| `chain-fwd-10-200` | L | 465041 | 13 | 410831 | 0 | 291827 | 36811 | 72029 |
| `chain-fwd-10-1000` | C1 | 2174863 | 13 | 1641940 | 0 | 13770899 | 229245 | 699293 |
| `chain-fwd-10-1000` | CI | 28894980 | 10176 | 18562606 | 0 | 168921639 | 3926032 | 8432324 |
| `chain-fwd-10-1000` | L | 2420889 | 13 | 2046906 | 0 | 1529008 | 229019 | 364331 |
| `running-seed-100` | C1 | 62161 | 6 | 42139 | 0 | 173997 | 9028 | 11541 |
| `running-seed-100` | CI | 231827 | 224 | 125457 | 0 | 541386 | 36331 | 35045 |
| `running-seed-100` | L | 63614 | 6 | 43642 | 0 | 124918 | 8622 | 10062 |
| `running-seed-1000` | C1 | 616331 | 6 | 409143 | 0 | 1734391 | 89684 | 114017 |
| `running-seed-1000` | CI | 2300417 | 2024 | 1219067 | 0 | 5438684 | 360395 | 346081 |
| `running-seed-1000` | L | 630408 | 6 | 422422 | 0 | 1230885 | 85686 | 99042 |
| `field-chain-2` | C1 | 1354 | 3 | 1963 | 0 | 13129 | 71 | 356 |
| `field-chain-2` | CI | 4454 | 17 | 5777 | 0 | 39163 | 368 | 1102 |
| `field-chain-2` | L | 1358 | 3 | 2019 | 0 | 11899 | 59 | 319 |
| `field-chain-5` | C1 | 2438 | 3 | 3136 | 0 | 17218 | 143 | 623 |
| `field-chain-5` | CI | 18130 | 53 | 18779 | 0 | 103945 | 1751 | 3958 |
| `field-chain-5` | L | 2457 | 3 | 3081 | 0 | 14698 | 116 | 547 |
| `field-chain-10` | C1 | 4248 | 3 | 5091 | 0 | 24068 | 263 | 1068 |
| `field-chain-10` | CI | 64839 | 153 | 56821 | 0 | 268894 | 6963 | 12667 |
| `field-chain-10` | L | 4551 | 3 | 4955 | 0 | 19472 | 301 | 936 |
| `field-chain-25` | C1 | 9691 | 3 | 10956 | 0 | 44828 | 623 | 2403 |
| `field-chain-25` | CI | 375156 | 753 | 290731 | 0 | 1196821 | 41913 | 68258 |
| `field-chain-25` | L | 10070 | 3 | 10265 | 0 | 34157 | 586 | 2076 |
| `field-chain-50` | C1 | 18788 | 3 | 20731 | 0 | 79428 | 1223 | 4628 |
| `field-chain-50` | CI | 1423130 | 2754 | 1077581 | 0 | 4188846 | 157663 | 258908 |
| `field-chain-50` | L | 19293 | 3 | 19115 | 0 | 58632 | 1061 | 3976 |
| `field-chain-100` | C1 | 37028 | 3 | 40281 | 0 | 148663 | 2423 | 9078 |
| `field-chain-100` | CI | 5540919 | 10510 | 4142291 | 0 | 15600842 | 610669 | 1007979 |
| `field-chain-100` | L | 39764 | 3 | 37268 | 0 | 108051 | 2911 | 7866 |
| `sum-computed-100` | C1 | 79941 | 6 | 61977 | 0 | 302716 | 10018 | 18339 |
| `sum-computed-100` | L | 81994 | 6 | 60735 | 0 | 58949 | 9506 | 10001 |
| `share-100` | C1 | 404802 | 507 | 527332 | 0 | 859848 | 8510 | 115141 |
| `share-100` | L | 251458 | 507 | 109667 | 0 | 368412 | 8510 | 37311 |
| `totals-above-100` | C1 | 93571 | 6 | 76284 | 0 | 355274 | 10640 | 23838 |
| `totals-above-100` | CI | 439257 | 2412 | 224391 | 0 | 1142798 | 65374 | 72805 |
| `totals-above-100` | L | 88858 | 1098 | 68111 | 0 | 238947 | 8900 | 17955 |
| `sum-computed-1000` | C1 | 780469 | 6 | 592527 | 0 | 3007082 | 98218 | 178989 |
| `sum-computed-1000` | L | 804122 | 6 | 583269 | 0 | 558651 | 93206 | 95951 |
| `share-1000` | C1 | 32831208 | 6749 | 46644239 | 0 | 73376804 | 80194 | 10148743 |
| `share-1000` | L | 19595440 | 6725 | 7363716 | 0 | 42323236 | 80194 | 3069804 |
| `totals-above-1000` | C1 | 912899 | 6 | 731484 | 0 | 3514177 | 104240 | 232188 |
| `totals-above-1000` | CI | 4295839 | 29053 | 2123405 | 0 | 11523369 | 636242 | 709639 |
| `totals-above-1000` | L | 858638 | 13518 | 637002 | 0 | 2394047 | 83284 | 174597 |
| `two-level-100` | C1 | 75186 | 199 | 54050 | 0 | 206711 | 9636 | 14570 |
| `two-level-100` | CI | 351282 | 1791 | 160399 | 0 | 658455 | 54815 | 44291 |
| `two-level-100` | L | 71577 | 691 | 47099 | 0 | 139080 | 8615 | 10880 |
| `remote-100` | C1 | 286497 | 6 | 360852 | 0 | 825722 | 8991 | 79178 |
| `remote-100` | L | 166392 | 6 | 99770 | 0 | 230837 | 8991 | 25776 |
| `remote-1000` | C1 | 2858122 | 6 | 3593202 | 0 | 8227103 | 89091 | 789728 |
| `remote-1000` | L | 1646326 | 6 | 957104 | 0 | 2224391 | 89091 | 251226 |
| `marked-100` | C1 | 63287 | 6 | 36084 | 0 | 164563 | 9035 | 10068 |
| `marked-100` | L | 66044 | 6 | 40409 | 0 | 41427 | 9035 | 6507 |
| `durations-100` | C1 | 72896 | 206 | 53970 | 0 | 428148 | 7780 | 26013 |
| `durations-100` | L | 75670 | 206 | 60700 | 0 | 184560 | 7780 | 16562 |
