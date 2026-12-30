# Classic and loeb engines: seconds and allocation

This report compares whole-table recalculation with the classic engine
(`org-table-recalculate` of Org) and with the loeb engine
(`org-table-loeb.el`) on 47 tables, in wall-clock seconds and in memory
allocated.  The suite was run twice.  The tables are those of the first
run (`engine-comparison.jsonl`); the second run
(`engine-comparison-run2.jsonl`) is compared with it under "Second run".

## Verdict

The loeb engine was faster than the classic engine in 46 of the 47
cases of the first run and 4% slower in one; in the second run it was
faster in all 47, that case included.  In both runs it allocated fewer cons cells in 27 cases
and more in 20, by 0.4% to 11%.

| Workload | Cases | Classic passes | Time, classic / loeb | Cons cells, classic / loeb | Verdict |
|----------|------:|---------------:|---------------------:|---------------------------:|---------|
| Independent column formulas (Calc and Lisp) | 8 | 1 | 1.09x to 1.40x | 0.93x to 1.00x | Loeb 9% to 40% faster; allocates 0.4% to 7.5% more cons cells |
| Field and range formulas | 4 | 1 | 1.33x to 1.70x | 1.05x to 1.07x | Loeb faster and allocates less |
| Backward dependencies (dependent columns, running total, chains in dependency order) | 9 | 1 | 0.96x to 1.49x | 0.90x to 1.08x | Loeb faster in 8 cases; `dep2-1000` 4% slower in the first run, 22% faster in the second; allocates 3% to 11% more cons cells in 8 cases |
| Forward chains (15 cases, 2 to 100 hops) | 15 | 3 to 101 | 2.78x to 139x | 3.28x to 139x | Loeb far faster and allocates far less; the gap grows with the depth |
| Fan-in, final after one pass (sums over computed fields, range in every line) | 4 | 1 | 1.28x to 1.88x | 0.97x to 1.68x | Loeb faster; 3% more cons cells for the sums, 40% fewer for the range in every line |
| Fan-in, totals read from above | 3 | 3 | 4.05x to 5.21x | 4.91x to 5.00x | Loeb 4 to 5 times faster and lighter |
| Remote references | 2 | 1 | 2.52x to 2.93x | 1.72x to 1.74x | Loeb faster and allocates less |
| Marked table with names, durations | 2 | 1 | 1.16x to 1.22x | 0.96x | Loeb faster; 4% more cons cells |

A ratio above 1 means that the classic engine needs more.  "Classic" is
the measurement which reaches the final table: `org-table-iterate` where
one pass does not, one pass otherwise.

Where the loeb engine loses:

- **Cons cells, single pass.**  In 20 of the 29 cases which the classic
  engine finishes in one pass, loeb allocates more cons cells: between
  0.4% and 11.3% more (`chain-back-5`, 25,890 against 23,269, is the
  largest).  In the same cases it allocates fewer string characters
  (1.4 to 10.6 times fewer) and fewer strings (1.15 to 2.2 times fewer),
  and more vector cells in 18 of them (up to 30% more, `col-lisp-1000`).
- **Time.**  `dep2-1000` (two columns, the second reading the first,
  1000 lines), first run: 0.1050 s for loeb against 0.1007 s for
  classic, 0.96x.  The second run did not repeat it: 0.0805 s against
  0.0979 s, 1.22x, the ratio which the same formulas give on 100 lines
  (1.18x and 1.22x).  The loss is therefore not established; it is in
  the tables because the first run measured it.

Where it wins most: every table in which a formula reads a field which
the classic engine computes later.  One classic pass leaves such a table
unfinished, and `org-table-iterate` recalculates the whole table once
per link of the chain plus one pass to see that nothing changed.  The
loeb engine computes each field once, in one invocation:

| Chain | Classic passes | Classic, s | Loeb, s | Time | Cons cells |
|-------|---------------:|-----------:|--------:|-----:|-----------:|
| 2 columns, 20 lines | 3 | 0.0060 | 0.0015 | 3.9x | 3.3x |
| 5 columns, 20 lines | 6 | 0.0243 | 0.0038 | 6.4x | 6.7x |
| 10 columns, 20 lines | 11 | 0.0901 | 0.0053 | 16.9x | 12.1x |
| 25 columns, 20 lines | 26 | 0.6876 | 0.0135 | 50.9x | 29.8x |
| 50 columns, 20 lines | 51 | 3.4492 | 0.0322 | 107x | 63.4x |
| 10 columns, 1000 lines | 11 | 5.6567 | 0.2433 | 23.3x | 11.9x |
| 100 chained fields | 101 | 0.7365 | 0.0053 | 139x | 139x |

In these cases one classic pass costs about as much as the loeb
recalculation (for 50 columns, 0.0482 s against 0.0322 s) but does not
give the final table.

Garbage collection follows allocation.  No single-pass case triggered a
collection in either engine except `share-1000` (39 collections and
0.67 s for classic, 9 and 0.20 s for loeb) and `remote-1000` (2 for
classic, none for loeb).  Classic iteration triggered up to 23
collections (`chain-fwd-50`, 0.33 s); loeb triggered none in any
forward case.

## Second run

The whole suite was run a second time on the same machine, 9 minutes
after the first, with a load average between 2.2 and 5.6.

- Allocation is deterministic: all seven counters and the number of
  collections are identical in the two runs, for every case and engine.
- The table comparisons gave the same answers in all 47 cases.
- The time ratio of 45 cases moved by less than 9%.  Two moved more,
  both towards loeb: `dep2-1000` from 0.96x to 1.22x, and `chain-fwd-5`
  from 6.36x to 8.66x.  In the first run the loeb timings of these two
  cases were the widely spread ones (0.1016 to 0.1079 s and 0.0029 to
  0.0050 s; in the second run 0.0804 to 0.0807 s and 0.0027 to
  0.0029 s).
- Ranges of the time ratio per workload in the second run: independent
  1.08x to 1.41x; field and range 1.31x to 1.71x; backward 1.08x to
  1.54x; forward chains 2.84x to 141x; fan-in after one pass 1.17x to
  1.88x; totals read from above 4.02x to 5.24x; remote 2.51x to 3.15x;
  marked table and durations 1.11x to 1.22x.

## Correctness of the comparison

In all 47 cases the table computed by the loeb engine is the same text
as the final table of the classic engine, and a second loeb
recalculation leaves it unchanged.  In all 18 forward cases one classic
pass does not give the final table.  No case signalled an error or
reached the time limit.

## Method

- Machine: Apple M5 Ultra, 36 cores, macOS (Darwin arm64), host `titan`.
  The one-minute load average at the start of the cases was between 2.3
  and 8.1, from other work on the machine; it is recorded with every
  case in the results file.  The machine was not idle.
- GNU Emacs 31.1.50, `emacs -Q --batch`, one Emacs process per case.
- Org 9.8.7 development tree at commit `fe5791b9e`, and
  `org-table-loeb.el` at commit `26f6424`, both byte-compiled.
- A measurement is the whole of `org-table-recalculate` with argument
  `all` (or of `org-table-iterate` with a limit of 100000 passes) on a
  fresh buffer: reading the table, computing, storing and aligning.
  Before each run `garbage-collect` is called; `gc-cons-threshold` is
  the default of `emacs -Q` for both engines.
- Each measurement is run once without being counted, then 15 times
  when that run took less than 0.05 s, 9 times below 1 s, 5 times below
  5 s and 3 times otherwise.  The tables give the median, and for the
  seconds the fastest and the slowest run.
- Allocation is the difference of `memory-use-counts` around the call;
  collections and their time are the differences of `gcs-done` and
  `gc-elapsed`.
- The loeb engine runs with its defaults
  (`org-table-loeb-resolve-forward-references` and
  `org-table-loeb-allow-cycles` both non-nil).

To reproduce:

```bash
scripts/bench-perf.sh /path/to/org-mode results.jsonl
emacs -Q --batch -L /path/to/org-mode/lisp -L . -l scripts/bench-perf.el \
      --eval '(bench-perf-report "results.jsonl")'
```

The tables are in `bench-perf--cases` of `scripts/bench-perf.el`.  A
third argument of `bench-perf.sh` is a regexp selecting cases.

## Results

### Seconds

Median of the runs, with the fastest and the slowest run.
"To final" is `org-table-iterate` when one classic pass does
not give the final table, one pass otherwise.  The ratio is
classic to final divided by loeb: above 1 loeb is faster.

| Case | Classic, one pass | Final? | Classic, iterate | Passes | Loeb, once | Ratio | Same table |
|------|------------------:|:------:|-----------------:|-------:|-----------:|------:|:----------:|
| `col-calc-10` one Calc column formula, 10 lines | 0.0010 (0.0010-0.0011) | yes | - | 1 | 0.0010 (0.0010-0.0010) | 1.09x | yes |
| `col-calc-100` one Calc column formula, 100 lines | 0.0071 (0.0070-0.0073) | yes | - | 1 | 0.0062 (0.0061-0.0064) | 1.16x | yes |
| `col-calc-1000` one Calc column formula, 1000 lines | 0.0670 (0.0667-0.0675) | yes | - | 1 | 0.0579 (0.0578-0.0581) | 1.16x | yes |
| `col-calc-5000` one Calc column formula, 5000 lines | 0.3616 (0.3507-0.3923) | yes | - | 1 | 0.3183 (0.3098-0.3327) | 1.14x | yes |
| `col-wide-100` 8 Calc column formulas reading column 1, 100 lines | 0.0270 (0.0269-0.0277) | yes | - | 1 | 0.0194 (0.0193-0.0204) | 1.40x | yes |
| `col-lisp-100` one Lisp column formula, 100 lines | 0.0062 (0.0061-0.0063) | yes | - | 1 | 0.0057 (0.0056-0.0060) | 1.09x | yes |
| `col-lisp-1000` one Lisp column formula, 1000 lines | 0.0780 (0.0751-0.0828) | yes | - | 1 | 0.0685 (0.0672-0.0722) | 1.14x | yes |
| `col-lisp-string-100` Lisp column formula on strings, 100 lines | 0.0063 (0.0062-0.0065) | yes | - | 1 | 0.0056 (0.0055-0.0060) | 1.12x | yes |
| `field-100` 100 field formulas, one per line | 0.0093 (0.0092-0.0093) | yes | - | 1 | 0.0067 (0.0066-0.0068) | 1.38x | yes |
| `range-100` range formula @2$3..@>$3 over 100 lines | 0.0081 (0.0079-0.0090) | yes | - | 1 | 0.0061 (0.0060-0.0061) | 1.33x | yes |
| `range-1000` range formula @2$3..@>$3 over 1000 lines | 0.1077 (0.1051-0.1129) | yes | - | 1 | 0.0634 (0.0607-0.0658) | 1.70x | yes |
| `range-2d-100` range formula @2$3..@>$4 over 100 lines, 200 fields | 0.0117 (0.0116-0.0127) | yes | - | 1 | 0.0078 (0.0077-0.0079) | 1.49x | yes |
| `dep2-100` second column reads the first computed one, 100 lines | 0.0099 (0.0098-0.0101) | yes | - | 1 | 0.0084 (0.0082-0.0087) | 1.18x | yes |
| `running-100` running total reading the line above, 100 lines | 0.0080 (0.0078-0.0083) | yes | - | 1 | 0.0074 (0.0073-0.0076) | 1.08x | yes |
| `dep2-1000` second column reads the first computed one, 1000 lines | 0.1007 (0.1000-0.1335) | yes | - | 1 | 0.1050 (0.1016-0.1079) | 0.96x | yes |
| `running-1000` running total reading the line above, 1000 lines | 0.0781 (0.0776-0.0787) | yes | - | 1 | 0.0705 (0.0704-0.0744) | 1.11x | yes |
| `chain-back-2` chain of 2 columns, computed in dependency order, 20 lines | 0.0019 (0.0018-0.0020) | yes | - | 1 | 0.0015 (0.0015-0.0016) | 1.21x | yes |
| `chain-back-5` chain of 5 columns, computed in dependency order, 20 lines | 0.0035 (0.0034-0.0036) | yes | - | 1 | 0.0028 (0.0027-0.0028) | 1.28x | yes |
| `chain-back-10` chain of 10 columns, computed in dependency order, 20 lines | 0.0071 (0.0070-0.0074) | yes | - | 1 | 0.0053 (0.0052-0.0058) | 1.33x | yes |
| `chain-back-25` chain of 25 columns, computed in dependency order, 20 lines | 0.0195 (0.0194-0.0200) | yes | - | 1 | 0.0138 (0.0136-0.0144) | 1.41x | yes |
| `chain-back-50` chain of 50 columns, computed in dependency order, 20 lines | 0.0489 (0.0488-0.0494) | yes | - | 1 | 0.0328 (0.0318-0.0341) | 1.49x | yes |
| `chain-fwd-2` chain of 2 columns, computed against dependency order, 20 lines | 0.0019 (0.0019-0.0020) | no | 0.0060 (0.0059-0.0065) | 3 | 0.0015 (0.0015-0.0016) | 3.90x | yes |
| `chain-fwd-5` chain of 5 columns, computed against dependency order, 20 lines | 0.0036 (0.0035-0.0040) | no | 0.0243 (0.0241-0.0347) | 6 | 0.0038 (0.0029-0.0050) | 6.36x | yes |
| `chain-fwd-10` chain of 10 columns, computed against dependency order, 20 lines | 0.0068 (0.0067-0.0068) | no | 0.0901 (0.0886-0.1043) | 11 | 0.0053 (0.0052-0.0054) | 16.94x | yes |
| `chain-fwd-25` chain of 25 columns, computed against dependency order, 20 lines | 0.0190 (0.0188-0.0199) | no | 0.6876 (0.6637-0.7006) | 26 | 0.0135 (0.0134-0.0136) | 50.87x | yes |
| `chain-fwd-50` chain of 50 columns, computed against dependency order, 20 lines | 0.0482 (0.0477-0.0484) | no | 3.4492 (3.4261-3.5240) | 51 | 0.0322 (0.0319-0.0354) | 107.11x | yes |
| `chain-fwd-10-200` chain of 10 columns against dependency order, 200 lines | 0.0637 (0.0636-0.0650) | no | 0.9753 (0.9269-1.2520) | 11 | 0.0463 (0.0460-0.0472) | 21.07x | yes |
| `chain-fwd-10-1000` chain of 10 columns against dependency order, 1000 lines | 0.3441 (0.3197-0.3582) | no | 5.6567 (4.8276-6.4506) | 11 | 0.2433 (0.2422-0.2710) | 23.25x | yes |
| `running-seed-100` running total started by a field formula, 100 lines | 0.0081 (0.0080-0.0088) | no | 0.0279 (0.0277-0.0287) | 3 | 0.0073 (0.0072-0.0073) | 3.85x | yes |
| `running-seed-1000` running total started by a field formula, 1000 lines | 0.0810 (0.0808-0.1064) | no | 0.3035 (0.2989-0.3051) | 3 | 0.0705 (0.0701-0.0710) | 4.30x | yes |
| `field-chain-2` chain of 2 field formulas against dependency order | 0.0004 (0.0004-0.0005) | no | 0.0011 (0.0011-0.0011) | 3 | 0.0004 (0.0004-0.0004) | 2.78x | yes |
| `field-chain-5` chain of 5 field formulas against dependency order | 0.0006 (0.0006-0.0006) | no | 0.0031 (0.0030-0.0032) | 6 | 0.0005 (0.0005-0.0006) | 5.81x | yes |
| `field-chain-10` chain of 10 field formulas against dependency order | 0.0008 (0.0008-0.0009) | no | 0.0089 (0.0088-0.0090) | 11 | 0.0008 (0.0008-0.0008) | 11.02x | yes |
| `field-chain-25` chain of 25 field formulas against dependency order | 0.0016 (0.0016-0.0018) | no | 0.0449 (0.0446-0.0463) | 26 | 0.0015 (0.0015-0.0015) | 29.79x | yes |
| `field-chain-50` chain of 50 field formulas against dependency order | 0.0030 (0.0029-0.0031) | no | 0.1904 (0.1779-0.1917) | 51 | 0.0027 (0.0026-0.0027) | 71.51x | yes |
| `field-chain-100` chain of 100 field formulas against dependency order | 0.0057 (0.0056-0.0059) | no | 0.7365 (0.7338-0.7557) | 101 | 0.0053 (0.0052-0.0054) | 139.33x | yes |
| `sum-computed-100` sums over 100 computed fields | 0.0114 (0.0113-0.0115) | yes | - | 1 | 0.0087 (0.0086-0.0087) | 1.31x | yes |
| `share-100` range over 100 fields in every line | 0.0487 (0.0484-0.0489) | yes | - | 1 | 0.0259 (0.0258-0.0261) | 1.88x | yes |
| `totals-above-100` 100 lines read totals computed below them | 0.0141 (0.0140-0.0143) | no | 0.0444 (0.0442-0.0446) | 3 | 0.0110 (0.0109-0.0110) | 4.05x | yes |
| `sum-computed-1000` sums over 1000 computed fields | 0.1219 (0.1191-0.1362) | yes | - | 1 | 0.0949 (0.0937-0.1011) | 1.28x | yes |
| `share-1000` range over 1000 fields in every line | 8.1809 (8.1576-8.4572) | yes | - | 1 | 6.0858 (6.0492-6.1119) | 1.34x | yes |
| `totals-above-1000` 1000 lines read totals computed below them | 0.1711 (0.1700-0.1857) | no | 0.5794 (0.5681-0.5989) | 3 | 0.1112 (0.1108-0.1133) | 5.21x | yes |
| `two-level-100` sum of 100 shares of a total computed below them | 0.0102 (0.0101-0.0103) | no | 0.0338 (0.0337-0.0339) | 3 | 0.0083 (0.0082-0.0084) | 4.10x | yes |
| `remote-100` remote field and remote range in every line, 100 lines | 0.0418 (0.0417-0.0421) | yes | - | 1 | 0.0166 (0.0165-0.0167) | 2.52x | yes |
| `remote-1000` remote field and remote range in every line, 1000 lines | 0.5056 (0.4985-0.5171) | yes | - | 1 | 0.1725 (0.1630-0.1809) | 2.93x | yes |
| `marked-100` marked table with column and parameter names, 100 lines | 0.0077 (0.0075-0.0077) | yes | - | 1 | 0.0066 (0.0066-0.0067) | 1.16x | yes |
| `durations-100` duration formulas, 100 lines | 0.0119 (0.0118-0.0121) | yes | - | 1 | 0.0097 (0.0097-0.0098) | 1.22x | yes |

### Cons cells and garbage collection

Classic is the measurement which reaches the final table.

| Case | Classic conses | Loeb conses | Ratio | Classic GCs | Loeb GCs | Classic GC s | Loeb GC s |
|------|---------------:|------------:|------:|------------:|---------:|-------------:|----------:|
| `col-calc-10` | 6673 | 7000 | 0.95x | 0 | 0 | 0.0000 | 0.0000 |
| `col-calc-100` | 57159 | 59916 | 0.95x | 0 | 0 | 0.0000 | 0.0000 |
| `col-calc-1000` | 564781 | 591838 | 0.95x | 0 | 0 | 0.0000 | 0.0000 |
| `col-calc-5000` | 2831642 | 2966699 | 0.95x | 0 | 0 | 0.0000 | 0.0000 |
| `col-wide-100` | 180727 | 194199 | 0.93x | 0 | 0 | 0.0000 | 0.0000 |
| `col-lisp-100` | 52159 | 52418 | 1.00x | 0 | 0 | 0.0000 | 0.0000 |
| `col-lisp-1000` | 514781 | 516840 | 1.00x | 0 | 0 | 0.0000 | 0.0000 |
| `col-lisp-string-100` | 51505 | 52564 | 0.98x | 0 | 0 | 0.0000 | 0.0000 |
| `field-100` | 68644 | 64190 | 1.07x | 0 | 0 | 0.0000 | 0.0000 |
| `range-100` | 63889 | 60720 | 1.05x | 0 | 0 | 0.0000 | 0.0000 |
| `range-1000` | 631811 | 599842 | 1.05x | 0 | 0 | 0.0000 | 0.0000 |
| `range-2d-100` | 83485 | 78012 | 1.07x | 0 | 0 | 0.0000 | 0.0000 |
| `dep2-100` | 70326 | 75798 | 0.93x | 0 | 0 | 0.0000 | 0.0000 |
| `running-100` | 60989 | 63421 | 0.96x | 0 | 0 | 0.0000 | 0.0000 |
| `dep2-1000` | 697048 | 751120 | 0.93x | 0 | 0 | 0.0000 | 0.0000 |
| `running-1000` | 604383 | 628415 | 0.96x | 0 | 0 | 0.0000 | 0.0000 |
| `chain-back-2` | 12001 | 13071 | 0.92x | 0 | 0 | 0.0000 | 0.0000 |
| `chain-back-5` | 23269 | 25890 | 0.90x | 0 | 0 | 0.0000 | 0.0000 |
| `chain-back-10` | 44841 | 49247 | 0.91x | 0 | 0 | 0.0000 | 0.0000 |
| `chain-back-25` | 112629 | 116390 | 0.97x | 0 | 0 | 0.0000 | 0.0000 |
| `chain-back-50` | 245679 | 228365 | 1.08x | 0 | 0 | 0.0000 | 0.0000 |
| `chain-fwd-2` | 43671 | 13151 | 3.32x | 0 | 0 | 0.0000 | 0.0000 |
| `chain-fwd-5` | 176605 | 26210 | 6.74x | 0 | 0 | 0.0000 | 0.0000 |
| `chain-fwd-10` | 605835 | 49997 | 12.12x | 0 | 0 | 0.0000 | 0.0000 |
| `chain-fwd-25` | 3524740 | 118380 | 29.77x | 5 | 0 | 0.0747 | 0.0000 |
| `chain-fwd-50` | 14729406 | 232341 | 63.40x | 23 | 0 | 0.3336 | 0.0000 |
| `chain-fwd-10-200` | 5842477 | 465041 | 12.56x | 6 | 0 | 0.1041 | 0.0000 |
| `chain-fwd-10-1000` | 28894993 | 2420889 | 11.94x | 16 | 0 | 0.4015 | 0.0000 |
| `running-seed-100` | 231827 | 63614 | 3.64x | 0 | 0 | 0.0000 | 0.0000 |
| `running-seed-1000` | 2300418 | 630408 | 3.65x | 1 | 0 | 0.0203 | 0.0000 |
| `field-chain-2` | 4454 | 1358 | 3.28x | 0 | 0 | 0.0000 | 0.0000 |
| `field-chain-5` | 18130 | 2457 | 7.38x | 0 | 0 | 0.0000 | 0.0000 |
| `field-chain-10` | 64839 | 4551 | 14.25x | 0 | 0 | 0.0000 | 0.0000 |
| `field-chain-25` | 375156 | 10070 | 37.25x | 0 | 0 | 0.0000 | 0.0000 |
| `field-chain-50` | 1423131 | 19293 | 73.76x | 2 | 0 | 0.0247 | 0.0000 |
| `field-chain-100` | 5540919 | 39764 | 139.35x | 7 | 0 | 0.0885 | 0.0000 |
| `sum-computed-100` | 79941 | 81994 | 0.97x | 0 | 0 | 0.0000 | 0.0000 |
| `share-100` | 404802 | 251458 | 1.61x | 0 | 0 | 0.0000 | 0.0000 |
| `totals-above-100` | 439257 | 88858 | 4.94x | 0 | 0 | 0.0000 | 0.0000 |
| `sum-computed-1000` | 780469 | 804122 | 0.97x | 0 | 0 | 0.0000 | 0.0000 |
| `share-1000` | 32831215 | 19595441 | 1.68x | 39 | 9 | 0.6725 | 0.1972 |
| `totals-above-1000` | 4295841 | 858638 | 5.00x | 3 | 0 | 0.0478 | 0.0000 |
| `two-level-100` | 351282 | 71577 | 4.91x | 0 | 0 | 0.0000 | 0.0000 |
| `remote-100` | 286497 | 166392 | 1.72x | 0 | 0 | 0.0000 | 0.0000 |
| `remote-1000` | 2858124 | 1646326 | 1.74x | 2 | 0 | 0.0387 | 0.0000 |
| `marked-100` | 63287 | 66044 | 0.96x | 0 | 0 | 0.0000 | 0.0000 |
| `durations-100` | 72896 | 75670 | 0.96x | 0 | 0 | 0.0000 | 0.0000 |

### All allocation counters

Elements of `memory-use-counts`, allocated during the measurement.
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
| `chain-fwd-5` | CI | 176605 | 163 | 119203 | 0 | 865853 | 22204 | 44854 |
| `chain-fwd-5` | L | 26210 | 8 | 23726 | 0 | 23252 | 2104 | 3890 |
| `chain-fwd-10` | C1 | 44987 | 13 | 34735 | 0 | 284059 | 4691 | 14251 |
| `chain-fwd-10` | CI | 605835 | 373 | 390553 | 0 | 3323899 | 77337 | 171166 |
| `chain-fwd-10` | L | 49997 | 13 | 43327 | 0 | 36460 | 4279 | 7531 |
| `chain-fwd-25` | C1 | 112637 | 28 | 80245 | 0 | 830239 | 10946 | 38731 |
| `chain-fwd-25` | CI | 3524740 | 1308 | 2152763 | 0 | 24837194 | 439093 | 1193617 |
| `chain-fwd-25` | L | 118380 | 28 | 101959 | 0 | 82304 | 10590 | 19090 |
| `chain-fwd-50` | C1 | 245387 | 53 | 156095 | 0 | 2100539 | 21371 | 89531 |
| `chain-fwd-50` | CI | 14729406 | 3876 | 8255643 | 0 | 134678519 | 1700771 | 5942496 |
| `chain-fwd-50` | L | 232341 | 53 | 199683 | 0 | 156779 | 21087 | 38033 |
| `chain-fwd-10-200` | C1 | 435619 | 13 | 329940 | 0 | 2754799 | 45245 | 139893 |
| `chain-fwd-10-200` | CI | 5842477 | 2179 | 3702012 | 0 | 33077343 | 748066 | 1681515 |
| `chain-fwd-10-200` | L | 465041 | 13 | 410831 | 0 | 291827 | 36811 | 72029 |
| `chain-fwd-10-1000` | C1 | 2174864 | 14 | 1641940 | 0 | 13770899 | 229245 | 699293 |
| `chain-fwd-10-1000` | CI | 28894993 | 10189 | 18562606 | 0 | 168921543 | 3926032 | 8432321 |
| `chain-fwd-10-1000` | L | 2420889 | 13 | 2046906 | 0 | 1529008 | 229019 | 364331 |
| `running-seed-100` | C1 | 62161 | 6 | 42139 | 0 | 173997 | 9028 | 11541 |
| `running-seed-100` | CI | 231827 | 224 | 125457 | 0 | 541374 | 36331 | 35044 |
| `running-seed-100` | L | 63614 | 6 | 43642 | 0 | 124918 | 8622 | 10062 |
| `running-seed-1000` | C1 | 616331 | 6 | 409143 | 0 | 1734391 | 89684 | 114017 |
| `running-seed-1000` | CI | 2300418 | 2025 | 1219067 | 0 | 5438672 | 360395 | 346080 |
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
| `field-chain-25` | CI | 375156 | 753 | 290731 | 0 | 1196809 | 41913 | 68257 |
| `field-chain-25` | L | 10070 | 3 | 10265 | 0 | 34157 | 586 | 2076 |
| `field-chain-50` | C1 | 18788 | 3 | 20731 | 0 | 79428 | 1223 | 4628 |
| `field-chain-50` | CI | 1423131 | 2755 | 1077581 | 0 | 4188834 | 157663 | 258907 |
| `field-chain-50` | L | 19293 | 3 | 19115 | 0 | 58632 | 1061 | 3976 |
| `field-chain-100` | C1 | 37028 | 3 | 40281 | 0 | 148663 | 2423 | 9078 |
| `field-chain-100` | CI | 5540919 | 10510 | 4142291 | 0 | 15600830 | 610669 | 1007978 |
| `field-chain-100` | L | 39764 | 3 | 37268 | 0 | 108051 | 2911 | 7866 |
| `sum-computed-100` | C1 | 79941 | 6 | 61977 | 0 | 302716 | 10018 | 18339 |
| `sum-computed-100` | L | 81994 | 6 | 60735 | 0 | 58949 | 9506 | 10001 |
| `share-100` | C1 | 404802 | 507 | 527332 | 0 | 859848 | 8510 | 115141 |
| `share-100` | L | 251458 | 507 | 109667 | 0 | 368412 | 8510 | 37311 |
| `totals-above-100` | C1 | 93571 | 6 | 76284 | 0 | 355274 | 10640 | 23838 |
| `totals-above-100` | CI | 439257 | 2412 | 224391 | 0 | 1142786 | 65374 | 72804 |
| `totals-above-100` | L | 88858 | 1098 | 68111 | 0 | 238947 | 8900 | 17955 |
| `sum-computed-1000` | C1 | 780469 | 6 | 592527 | 0 | 3007082 | 98218 | 178989 |
| `sum-computed-1000` | L | 804122 | 6 | 583269 | 0 | 558651 | 93206 | 95951 |
| `share-1000` | C1 | 32831215 | 6756 | 46644239 | 0 | 73376757 | 80194 | 10148742 |
| `share-1000` | L | 19595441 | 6726 | 7363716 | 0 | 42323236 | 80194 | 3069804 |
| `totals-above-1000` | C1 | 912899 | 6 | 731484 | 0 | 3514177 | 104240 | 232188 |
| `totals-above-1000` | CI | 4295841 | 29055 | 2123405 | 0 | 11523357 | 636242 | 709638 |
| `totals-above-1000` | L | 858638 | 13518 | 637002 | 0 | 2394047 | 83284 | 174597 |
| `two-level-100` | C1 | 75186 | 199 | 54050 | 0 | 206711 | 9636 | 14570 |
| `two-level-100` | CI | 351282 | 1791 | 160399 | 0 | 658443 | 54815 | 44290 |
| `two-level-100` | L | 71577 | 691 | 47099 | 0 | 139080 | 8615 | 10880 |
| `remote-100` | C1 | 286497 | 6 | 360852 | 0 | 825722 | 8991 | 79178 |
| `remote-100` | L | 166392 | 6 | 99770 | 0 | 230837 | 8991 | 25776 |
| `remote-1000` | C1 | 2858124 | 8 | 3593202 | 0 | 8227103 | 89091 | 789728 |
| `remote-1000` | L | 1646326 | 6 | 957104 | 0 | 2224391 | 89091 | 251226 |
| `marked-100` | C1 | 63287 | 6 | 36084 | 0 | 164563 | 9035 | 10068 |
| `marked-100` | L | 66044 | 6 | 40409 | 0 | 41427 | 9035 | 6507 |
| `durations-100` | C1 | 72896 | 206 | 53970 | 0 | 428148 | 7780 | 26013 |
| `durations-100` | L | 75670 | 206 | 60700 | 0 | 184560 | 7780 | 16562 |
