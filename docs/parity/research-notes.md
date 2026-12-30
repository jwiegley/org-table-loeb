# Research notes: classic engine behaviour (working file)

Source of truth: `org-mode/lisp/org-table-formula.el` (fork at fe5791b9e),
`org-table-core.el`, `org-table-edit.el`, `org-table-align.el`, the manual
section "The Spreadsheet", Worg (`org-faq.org`, `org-hacks.org`,
`org-tutorials/org-spreadsheet-*.org`, `org-lookups.org`),
`testing/lisp/test-org-table.el`, and Stack Overflow/Emacs.SE answers.

## Probed classic behaviours (emacs -Q --batch, one process per case)

| Case | Classic result |
|------|----------------|
| `@I$2=7` (LHS hline-relative) | user-error "Can't assign to hline relative reference" |
| `$5=$1+$2` on 2-column table | columns created silently (goto-column `force`) |
| `@1$4=...` on 2-column table | user-error "Missing columns in the table.  Aborting" (policy variable) |
| `$2=@II` where `@II` is the real last hline | **infinite loop** in `org-table-get-range` |
| cell text containing `$2`, Lisp formula `(concat $1 $2)` | **infinite loop** (substituted text is rescanned) |
| `$2=$1+$9` | user-error `Invalid field specifier "$9"` |
| `vsum($1..$9)` | error "End index out of bounds: 9" (`cl-subseq`) |
| `@1$1..@2$5` beyond width | user-error "Not in table data field" |
| `1/0` | field is `1/0` (Calc symbolic result) |
| `'(car 1)` | `#ERROR` |
| `'(list 1 2)` | `#ERROR` (consp result) |
| `'(ignore)` | `nil` |
| `@5$1=1` on 2-row table | raw `args-out-of-range` |
| `$2=@-1$1+1` without header | user-error "Row descriptor -1 leads outside table", rows before it already written |
| `$2=$3+1::$3=$1+1` | single pass uses stale `$3`; `iterate` converges in 3 |
| `$10=1::$2=..::$3=..` | formulas sorted by `string<` of LHS (`$10` first) |
| marked table (`#`, `*`) | column formulas only on `#`/`*` lines, header rows included |
| leading hline | does not start the header; header ends at first hline after a data line |
| `/` in first field | line skipped by column formulas but does not switch on marked mode |
| `$1=$2+1::$2=$1+1`, iterate | `21`,`22` then "No convergence after 10 iterations" |
| string containing `@` before a real reference | range loop stops, later refs unsubstituted, `#ERROR` |
| `$<<` and `$>` naming the same column | both evaluated, last in sort order wins |
| `$0;%.1f` | reformats the current field in place (self reference) |
| `vsum(@I..@I)` | single field: first data line below the hline |
| `$-7` (relative column before column 1) | clamps to column 1 |
| `;%s!` on a Lisp string result | `format` applied to `(string-to-number ev)` -> `0!` |
| `%d items` as format | flags `t`, `e`, `s`... are stripped from the format first -> `0 iems` |
| timestamps | inactive ones are activated for Calc, active results deactivated |
| `org-table-formula-field-format` | wraps every formula result |
| result containing newline | newline removed by `org-table-justify-field-maybe` |
| `&1` old row reference | user-error |
