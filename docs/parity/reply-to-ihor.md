# Draft reply to Ihor Radchenko (not sent)

Re: An idea of efficient calculation of Org-tables
In reply to the report of 2026-08-23.

---

Ihor,

Thank you for the harness and the report.  All six divergences were real,
and they shared a cause that fixing them one by one would not have removed:
the engine had its own reference parser, its own flag parser and its own
formatter, each an approximation of `org-table-eval-formula`.  So I threw
those away.

**What changed structurally.**  The engine no longer reimplements the
formula language.  Substitution, mode-string parsing, Calc/Lisp evaluation
and result formatting now follow `org-table-eval-formula` step by step and
call the same helpers (`org-table-make-reference`,
`org-table--descriptor-line`, `org-table-formula-substitute-names`,
`org-table-formula-handle-first/last-rc`, `org-table-get-remote-range`,
`org-table-time-string-to-seconds`, ...).  The only difference is where a
field value comes from: a getter that forces the Löb thunk of that field
instead of reading the buffer.  The dependency graph is obtained by running
that same substitution once with a recording getter, so there is no second
parser that could disagree with evaluation.  What to compute, and in which
order, mirrors the first half of `org-table-recalculate` (sorting, header
and recalc-mark rules, LHS expansion, column creation, the same errors).

## Your six items

Each is pinned by a test in `test-org-table-loeb.el` that compares both
engines and also asserts the literal expected value.

1. **Iteration froze SCC cells.**  Fields in a cycle are now computed the
   way the classic engine computes them: one sweep per pass, in classic
   order, each reading the previous value of cycle members that come later.
   `org-table-iterate` is not reimplemented; its own loop calls back into
   the engine once per pass, so the messages and the 10-pass limit are
   literally the classic ones.
   `floor(($1+@1$2)/2)` gives `99`, "Convergence after 8 iterations";
   `@1$1=1+@1$1` gives `10` and "No convergence after 10 iterations".
   Tests: `parity-iterate-convergent`, `parity-iterate-divergent`,
   `parity-iterate-messages`, `parity-iterate-mutual`.
2. **Negative precision flags.**  The flag loop is the classic one
   (`\([pnfse]\)\(-?[0-9]+\)`).  The "preserve empty" `f-1` branch is gone,
   along with the function that contained it.
   Tests: `parity-f-neg-1`, `parity-f-neg-2`,
   `parity-signed-precision-flags`.
3. **Omitted column in a range end.**  Ranges go through a port of
   `org-table-get-range`: an omitted column is the current column on either
   end, and bare row ranges work.  `range-implicit-column` blessed the bug,
   as you said; it now asserts the current-column semantics.
   Tests: `parity-bare-row-range`, `parity-end-col-omitted`,
   `parity-rel-range-end-col`, `range-implicit-column`.
4. **Self-reference through `$>`.**  A formula reading its own field gets
   the value the field had before the formula was applied.
   Tests: `parity-self-ref-dollar-gt`, `parity-self-reference`.
5. **`L` flag.**  Follows from using `org-table-make-reference` with
   `lispp` = `literal`.  Test: `parity-L-flag-substring`.
6. **`E` flag and quoted `"nan"`.**  Follows from substituting text the
   classic way instead of treating quoted strings specially.
   Test: `parity-E-nan-if`.

`scripts/compare-loeb.el` is your harness, checked in; it exits non-zero on
any divergence and reports 10/10 MATCH.  The compare macro takes the
optional ALL argument you suggested and now compares the buffer text, the
error signaled, and the final message when iterating.

## Additional items

- Every `defcustom` has `:package-version '(Org . "10.0")` and `:safe`.
- The Commentary describes what the code does.  No "fallback" is claimed;
  CLAUDE.md, the READMEs and the ORG-NEWS entry were rewritten to match.

## What you said you did not cover

- **Cross-file and `org-id` remote references**: fields, ranges, names of
  the remote table, durations, indirection through a field, a missing
  table.  Tests `test-org-table-loeb-parity/remote-id-other-file`,
  `remote-id-same-file`, `remote-id-names-and-modes`, `remote-indirect-id`,
  `remote-missing`.
- **`constants.el`**: `$c/$1/$cm` from the manual, in SI and cgs, and the
  priority of table parameters and `org-table-formula-constants` over it.
  Tests `constants-el`, `constants-priority`.  `constants.el` 2.11a is
  vendored under `testing/fixtures/` for this.

## So that this does not happen a third time

- **Feature inventory** (`docs/parity/feature-inventory.md`): 150
  behaviours of the classic engine, each with its source
  (`org-table-formula.el`, the manual, Worg, `test-org-table.el`, Stack
  Overflow idioms) and the parity test that pins it
  (`test-org-table-loeb-parity.el`).
- **Org's own suite**: `scripts/run-upstream-tests.sh` runs
  `testing/lisp/test-org-table.el` unmodified with the loeb engine
  selected: 80/80 in both settings of forward-reference resolution, with
  87 whole-table recalculations going through the engine (`docs/parity/upstream-suite.md`).
- **Differential fuzzer** (`scripts/fuzz.sh`, `fuzz-diff-check`): seeded
  random tables and formulas covering every reference form, ranges, all
  mode flags, Calc and Lisp, marked lines, names, durations, remote
  references, column creation and iteration.  It checks that both engines
  produce the same buffer, the same error and the same iteration message.
  It also checks that, without cycles, the default setting gives the table
  classic converges to.  Last run: 20,000 seeds, 0 divergences, 0 hangs
  (`scripts/fuzz.sh /path/to/org-mode 1 20000 500`; `(fuzz-diff-show SEED)`
  reproduces a case).  400 seeds run in the ERT suite and in CI.
- It found real bugs beyond your six, all fixed: several formulas naming
  one field (`$<<` and `$>`), a field formula whose column may not be
  created (classic evaluates it and drops the result), the place where
  a pass stops after an error, and reads of columns that a later formula
  creates.

## Where the engines differ on purpose

`docs/parity/intentional-differences.md` has the full list.  The ones that
matter:

- **Forward references.**  For `$2=$3+1::$3=$1+1` one classic pass leaves
  `$2` stale; the loeb engine gives the table classic reaches by iterating.
  That is the point of the engine, but it is a difference, so it is an
  option: with `org-table-loeb-resolve-forward-references` set to nil one
  loeb pass equals one classic pass on every table.  The parity tests and
  the fuzzer run in that setting, and separately check that the default
  equals classic's fixed point when there is no cycle.
- **Two inputs on which the classic engine does not terminate** signal an
  error instead: a field whose text is a reference to itself (the
  substituted text is rescanned forever), and a field reference to a
  closing hline (`org-table-get-range` searches forward forever).  I have
  not patched these in my Org checkout; they are probably worth a separate
  bug report.
- Cycles are computed like classic by default.  `org-table-loeb-allow-cycles`
  set to nil turns them into an error naming the fields, and
  `org-table-loeb-show-cycles` lists them.

## Performance

`scripts/bench-engines.sh` times both engines through
`org-table-recalculate` on the same buffers, 15 cases, and checks they end
with the same table (`docs/parity/benchmarks.md`).  Byte-compiled, loeb is
faster in all 15: 1.1x to 1.3x for plain column formulas, 1.9x to 2.6x with
ranges or remote references in every line (a remote reference is looked up
once per recalculation), and 1.9x to 42x for tables with forward
references, where classic needs one pass per link of the dependency chain.
With both engines loaded from source, uncompiled, the simplest cases are
at parity (lowest measured 0.96x, within run-to-run noise); I report that
rather than hide it.

## Not done

- Recalculating a single line (`C-c *`) still uses the classic engine, as
  before.
- A formula result containing `|` changes the table structure when stored;
  such a table is handed to the classic engine before anything is written.

John
