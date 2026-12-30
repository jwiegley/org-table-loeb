# Org's own table tests under the loeb engine

`scripts/run-upstream-tests.sh /path/to/org-mode` runs
`testing/lisp/test-org-table.el` from the Org tree, unmodified, in three
fresh `emacs -Q --batch` processes.  `scripts/run-upstream-tests.el`
installs the advice, selects the engine, and counts how many whole-table
recalculations the loeb engine performed.

Result on 2026-12-29 (Org fork `fe5791b9e`, Emacs 31.1.50):

```
== classic engine (baseline)
Ran 80 tests, 80 results as expected, 0 unexpected
Engine: classic; recalculations by the loeb engine: 0
== loeb engine, classic pass order
Ran 80 tests, 80 results as expected, 0 unexpected
Engine: loeb; recalculations by the loeb engine: 87
== loeb engine, forward references resolved
Ran 80 tests, 80 results as expected, 0 unexpected
Engine: loeb; recalculations by the loeb engine: 87
```

There are no exceptions: every upstream test passes with the loeb engine in
both settings of `org-table-loeb-resolve-forward-references`.

Notes:

- The file defines 82 `ert-deftest` forms, two of which reuse a name, so ERT
  runs 80 tests.
- Tests that call `org-table-eval-formula` directly, or recalculate a single
  line, use the classic code path by design; the 87 recalculations are the
  whole-table and iteration passes.
- The script copies the `lisp` directory to a temporary directory and
  generates `org-loaddefs.el` there.  Without it one upstream test
  (`test-org-table/copy-down`) fails with either engine on an autoload of
  `org-clock`, which is unrelated to formulas.

## Fuzz run of record

`scripts/fuzz.sh /path/to/org-mode 1 20000 500` on 2026-12-29, with the generator
including standard (`B2`) references:

```
total: 20000 seeds from 1, 0 divergences, 0 hangs, 0 skipped (Lisp nesting exhausted)
```
