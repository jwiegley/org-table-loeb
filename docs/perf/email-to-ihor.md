# Draft e-mail to Ihor and emacs-orgmode (not sent)

To: Ihor Radchenko
Cc: emacs-orgmode@gnu.org
Subject: Re: An idea of efficient calculation of Org-tables

---

Ihor,

After the parity work I wanted to know whether the loeb engine is
actually faster than the engine we have, or whether I had only made it
agree with it.  So I measured both, in seconds and in memory allocated.
Here is what I found, including the places where loeb does worse.

The short version

  - Where one pass of the classic engine already gives the final table,
    loeb is somewhat faster (about 1.1 to 1.9 times) and allocates about
    the same number of cons cells -- in most of these cases a few
    percent more.

  - Where a formula reads a field that the classic engine computes
    later, one classic pass does not give the final table, and
    `org-table-iterate' must recalculate the whole table once per link
    of the chain.  The loeb engine computes each field once.  Here the
    difference is large, and it grows with the depth of the chain.

What was measured

47 tables, each recalculated by both engines from the same text.  A
measurement is the whole of `org-table-recalculate' with argument
`all': reading the table, computing, storing the fields and aligning.
I recorded wall-clock seconds, the number and time of garbage
collections, and the counters of `memory-use-counts'.

Before any timing counts, the table that loeb produces is compared with
the final table of the classic engine.  They were the same text in all
47 cases, and a second loeb recalculation changed nothing in any of
them.

Setup: GNU Emacs 31.1.50, `emacs -Q --batch', one Emacs process per
table; Org main at fe5791b9e; both engines byte-compiled; Apple M5
Ultra.  The two engines take turns on each table, 5 to 25 turns, after
two runs that are not counted.  When the timings of a table were spread
by more than 15%, all its runs were thrown away and made again.  The
whole suite was run three times; the numbers below are the medians over
the three runs.  A fourth run was then compared with them: for all 47
tables its ratio fell inside the range already seen.

Tables that the classic engine finishes in one pass (29 cases)

                                        classic    loeb    times    cons cells
                                         (sec)    (sec)    faster   (loeb vs classic)
  one Calc column formula, 1000 lines    0.0747   0.0647    1.15     5% more
  one Lisp column formula, 1000 lines    0.0647   0.0592    1.09     0.4% more
  range formula over 1000 lines          0.1107   0.0634    1.75     5% fewer
  50 columns, each reading the one
    before it, 20 lines                  0.0523   0.0342    1.53     7% fewer
  sums over 1000 computed fields         0.1236   0.0963    1.28     3% more
  a range of 1000 fields read in
    every line                           8.5870   6.3968    1.34     40% fewer
  remote references, 1000 lines          0.5085   0.1694    3.00     42% fewer

Over these 29 cases loeb is 1.08 to 1.88 times faster, and 2.5 to 3.0
times faster for remote references, which it reads once and caches.  It
was not slower in any case, in any of the four runs.

Tables with forward references (18 cases)

Each formula below reads a field that the classic engine computes
later.  "Classic" is `org-table-iterate' run until the table stops
changing.

                                 passes   classic    loeb    times    fewer
                                           (sec)    (sec)    faster   cons cells
  chain of 2 columns, 20 lines       3    0.0065   0.0017     3.9      3.3x
  chain of 10 columns, 20 lines     11    0.0938   0.0057      17       12x
  chain of 25 columns, 20 lines     26    0.7332   0.0150      49       30x
  chain of 50 columns, 20 lines     51    3.6940   0.0356     104       63x
  chain of 10 columns, 1000 lines   11    7.1416   0.2567      28       12x
  chain of 100 single fields       101    0.7624   0.0055     138      139x
  1000 lines reading totals
    computed below them              3    0.5930   0.1151     5.2      5.0x

In none of the 18 cases did one classic pass give the final table.

Where loeb does worse, and what these numbers do not show

  - Cons cells.  In 20 of the 29 single-pass cases loeb allocates more
    cons cells than classic, by 0.4% to 11%.  It allocates fewer strings
    and fewer string characters in the same cases, and neither engine
    triggered a garbage collection in them, so I do not think it
    matters, but it is not a saving.

  - The machine was not idle.  Other work was running on it.  Three
    tables of the first run started under a load average of 8 to 17 on
    36 cores; the rest started below 8, most below 3.  Because the
    engines take turns, a slow moment falls on both, and the ratios of
    those three tables agree with the other runs.  Allocation does not
    depend on load: the counters were the same in every run, except
    that the classic engine differed by one cons cell in one table and
    by a few dozen string characters in another.

  - The single-pass gain is not something a user will notice.  Most of
    these tables take less than a tenth of a second with either engine.

  - The chains are built to be the worst case for the classic engine:
    every formula reads the field computed next.  A real table with one
    or two forward references needs two or three classic passes, which
    is the 3x to 5x end of the table above, not the 100x end.

  - `org-table-iterate' stops after 10 passes unless given a prefix
    argument.  I ran it with a high limit so that it could finish.  With
    the default, a chain of 10 fields already ends in "No convergence
    after 10 iterations", and a chain of 12 leaves the table unfinished
    as well.

  - One pass costs about the same in both engines.  For the chain of 50
    columns, one classic pass takes 0.0521 s and the loeb recalculation
    0.0356 s.  The gain comes from doing one pass in place of 51, not
    from a faster pass.

To reproduce

  scripts/bench-perf.sh /path/to/org-mode results.jsonl
  emacs -Q --batch -L /path/to/org-mode/lisp -L . \
        -l scripts/bench-perf.el \
        --eval '(bench-perf-report "results.jsonl")'

The tables are in `bench-perf--cases' of scripts/bench-perf.el.  The
full results, with every counter for every case, are in
docs/perf/engine-comparison.md in the repository:

  https://github.com/jwiegley/org-table-loeb

If there is a kind of table you think this misses, tell me and I will
add it.

John
