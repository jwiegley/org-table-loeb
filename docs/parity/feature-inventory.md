# Feature inventory: the classic Org table formula engine

This inventory lists every formula-evaluation behaviour of the classic
engine that the loeb engine must reproduce.  Each item cites where the
behaviour is defined and names the test that pins it.

Sources, abbreviated in the tables below:

- **F** — `lisp/org-table-formula.el` in the Org fork at `fe5791b9e`
  (function named after the colon).
- **C** — `lisp/org-table-core.el` (regexps, `org-table-analyze`).
- **E** — `lisp/org-table-edit.el`, **A** — `lisp/org-table-align.el`,
  **V** — `lisp/org-table-move.el`.
- **M** — Org manual, chapter "The Spreadsheet" (`doc/org-manual.org`),
  section named after the colon.
- **W** — Worg: `org-faq.org`, `org-hacks.org`,
  `org-tutorials/org-spreadsheet-intro.org`,
  `org-tutorials/org-spreadsheet-lisp-formulas.org`,
  `org-tutorials/org-lookups.org`.
- **T** — `testing/lisp/test-org-table.el` (test named after the colon).
- **SO** — Stack Overflow / Emacs Stack Exchange question number.
- **P** — behaviour established by probing the classic engine in
  `emacs -Q --batch`; see `research-notes.md`.

The "Test" column names tests in `test-org-table-loeb-parity.el`;
`parity/R01` stands for `test-org-table-loeb-parity/R01`.  Each test runs
its tables through both engines and compares the buffer text, the error
signaled and, when iterating, the final message.  `DIFF-n` refers to
a documented intentional difference in `intentional-differences.md`.

## 1. Field references

| ID | Behaviour | Source | Test |
|----|-----------|--------|------|
| R01 | `@R$C` absolute field reference | M:Field references; F:org-table-get-range | `parity/R01` |
| R02 | `$C` alone means column C in the current row | M:Field references; F:org-table-eval-formula ("Insert the references to fields in same row") | `parity/R02` |
| R03 | `@R` alone means row R in the current column | M:Field references; F:org-table-get-range (`c1` defaults to `col`) | `parity/R03` |
| R04 | `$+N`, `$-N` relative columns; `$0` current column | M:Field references; F:org-table-eval-formula | `parity/R04` |
| R05 | Relative column left of column 1 clamps to column 1 (`(max n 1)`) | F:org-table-eval-formula; P | `parity/R05` |
| R06 | `$N` beyond the fields of the row signals `Invalid field specifier "$N"` | F:org-table-eval-formula; P | `parity/R06` |
| R07 | `@+N`, `@-N` relative rows count data lines only; `@0` current row | M:Field references; F:org-table--descriptor-line | `parity/R07` |
| R08 | Relative row leaving the table signals `Row descriptor ... leads outside table` | F:org-table--row-type; SO 55785644; P | `parity/R08` |
| R09 | `org-table-relative-ref-may-cross-hline`: `t` crosses, `nil` sticks to the hline, `error` signals | F:defcustom; F:org-table--row-type | `parity/R09` |
| R10 | `@<`, `@>`, `$<`, `$>` and repeated forms (`@>>`, `$<<<`) | M:Field references; F:org-table-formula-handle-first/last-rc; T:first-rc, last-rc | `parity/R10` |
| R11 | First/last reference outside the table signals `Reference "..." in expression "..." points outside table` | F:org-table-formula-handle-first/last-rc | `parity/R11` |
| R12 | `@I`, `@II` absolute hlines; as a field they mean the first data line below the hline | M:Field references; F:org-table--descriptor-line; F:org-table-get-range (skips forward to a data line) | `parity/R12` |
| R13 | `@-I`, `@+I` hlines relative to the current line | M:Field references; F:org-table--descriptor-line | `parity/R13` |
| R14 | `@III+2`, `@I-1` data-line offsets from an hline | M:Field references; F:org-table--descriptor-line | `parity/R14` |
| R15 | A leading hline is not counted by `@I` | F:org-table--descriptor-line (`cl-decf hn`) | `parity/R15` |
| R16 | An imaginary hline ends the table; a reference to it resolves to the last line | F:org-table--row-type; C:org-table-analyze | `parity/R16` |
| R17 | `@#` and `$#` are replaced by the row and column number of the target field, in Calc and Lisp formulas, before any other substitution | M:Field coordinates in formulas; F:org-table-eval-formula | `parity/R17` |
| R18 | `B3`, `E&` standard references are converted when `org-table-use-standard-references` is non-nil | M:Field references; F:org-table-convert-refs-to-rc; T:org-table-convert-refs-to-rc/* | `parity/R18` |
| R19 | Old `&row` references signal an error | F:org-table--error-on-old-row-references; P | `parity/R19` |
| R20 | Absolute row beyond the table signals `args-out-of-range` | F:org-table--descriptor-line (`aref org-table-dlines`); P | `parity/R20` |
| R21 | Field reference to a column beyond a short row reads as empty | E:org-table-get-field; P | `parity/R21` |

## 2. Range references

| ID | Behaviour | Source | Test |
|----|-----------|--------|------|
| G01 | `@R1$C1..@R2$C2` rectangle, row-major order, corners sorted | M:Range references; F:org-table-get-range | `parity/G01` |
| G02 | `$C1..$C2` range in the current row, signed or unsigned | M:Range references; F:org-table-eval-formula ("Insert simple ranges") | `parity/G02` |
| G03 | An endpoint without a column means the current column, on either end (`@1$1..@3`, `@-1$-2..@-1`) | M:Range references; F:org-table-get-range (`c1`, `c2`) | `parity/G03` |
| G04 | Bare row range `@2..@-1` (canonical "sum this column") | F:org-table-get-range; SO 6688075 | `parity/G04` |
| G05 | `@I..II` short form without the second `@` | M:Range references; C:org-table-range-regexp | `parity/G05` |
| G06 | `@I..@II` covers the data lines between two hlines; hlines inside a range are skipped | M:Range references; F:org-table-get-range; E:org-table-copy-region | `parity/G06` |
| G07 | A range that collapses to one field is substituted as a field, not a vector | F:org-table-get-range ("Just one field") | `parity/G07` |
| G08 | Empty fields are removed from ranges unless `E` | M:Range references; F:org-table-make-reference | `parity/G08` |
| G09 | `$a..$b` out of bounds signals the `cl-subseq` error | F:org-table-eval-formula; P | `parity/G09` |
| G10 | Range corner beyond a row signals `Not in table data field` | E:org-table-copy-region; P | `parity/G10` |
| G11 | First/last and named columns inside ranges (`$<<<..$>>`, `$P..$Q`) | M:Range references | `parity/G11` |
| G12 | A range whose replacement contains the formula signals `invalid reference` | F:org-table-eval-formula | `parity/G12` |
| G13 | A lone `@` in a formula ends range substitution | F:org-table-eval-formula (`(> (length (match-string 0 form)) 1)`); P | `parity/G13` |

## 3. Names, parameters and constants

| ID | Behaviour | Source | Test |
|----|-----------|--------|------|
| N01 | `$name` column names from the `!` line | M:Advanced features; C:org-table-analyze; T:named-column | `parity/N01` |
| N02 | `$name` parameters from `$` lines (`max=50`) | M:Advanced features; C:org-table-analyze | `parity/N02` |
| N03 | Field names from `^` (above) and `_` (below) lines | M:Advanced features; C:org-table-analyze; T:named-field | `parity/N03` |
| N04 | `org-table-formula-constants` and `#+CONSTANTS:` | M:Named references; F:org-table-get-constant | `parity/N04` |
| N05 | `$PROP_Xyz` entry properties, inherited | M:Named references; F:org-table-get-constant; T:duration | `parity/N05` |
| N06 | `constants.el` constants and units (`$c/$1/$cm`) | M:Named references; F:org-table-get-constant | `parity/constants-el`, `parity/constants-priority` |
| N07 | Unknown names become `#UNDEFINED_NAME` | F:org-table-get-constant | `parity/N07` |
| N08 | Names are wrapped in parentheses in Calc formulas, bare in Lisp formulas | F:org-table-formula-substitute-names (`pp`) | `parity/N08` |
| N09 | Named values are converted to seconds when the formula has `T` or `t` | F:org-table-formula-substitute-names (`duration`) | `parity/N09` |
| N10 | Names inside `remote(...)` are left for the remote table | F:org-table-formula-substitute-names | `parity/N10` |
| N11 | The `%` parameter of a `$` line prefixes every mode string | F:org-table-eval-formula (`(assoc "%" org-table-local-parameters)`) | `parity/N11` |
| N12 | `org-table-formula-use-constants` nil disables name substitution only in direct `org-table-eval-formula` calls; recalculation always substitutes | F:org-table-recalculate | `parity/N12` |

## 4. Remote references

| ID | Behaviour | Source | Test |
|----|-----------|--------|------|
| X01 | `remote(NAME, REF)` field and range from a `#+NAME:`/`#+TBLNAME:` table in the same file | M:Remote references; F:org-table-get-remote-range; T:remote-reference-access | `parity/X01` |
| X02 | NAME may be an entry ID, also in another file; the first table of the entry is used | M:Remote references; F:org-table-get-remote-range | `parity/remote-id-other-file`, `parity/remote-id-same-file`, `parity/remote-id-names-and-modes`, `parity/remote-indirect-id` |
| X03 | REF may use names, first/last and standard references of the remote table | F:org-table-get-remote-range | `parity/X03` |
| X04 | Indirection: `remote($1, @>$2)`, `remote(@<, ...)` take the table name from a field | M:Remote references; F:org-table-remote-reference-indirection; T:remote-reference-indirect | `parity/X04` |
| X05 | `@@#$1`, `@1$$#`, `@$#$@#` combine field coordinates with remote references | M:Field coordinates in formulas; W:org-hacks | `parity/X05` |
| X06 | Missing remote table signals `Can't find remote table "..."` | F:org-table-get-remote-range | `parity/X06` |
| X07 | Remote durations are converted under `T`/`t`/`U` | F:org-table-eval-formula | `parity/X07` |
| X08 | Remote values obey `E`, `N`, `L` like local ones | F:org-table-eval-formula | `parity/X08` |

## 5. Mode flags

| ID | Behaviour | Source | Test |
|----|-----------|--------|------|
| M01 | Mode string is everything after the last `;` | F:org-table-eval-formula (`"\\(.*\\);\\(.*\\)"`); M:Emacs Lisp forms as formulas (trailing `;`) | `parity/M01` |
| M02 | `pN` precision; `nN`, `sN`, `eN`, `fN` float formats, with optional sign (`f-1`) | M:Formula syntax for Calc; F:org-table-eval-formula; W:org-faq (table-float-fraction) | `parity/M02` |
| M03 | `D`, `R` angle modes; `F` fraction; `S` symbolic; `u` units simplification | M:Formula syntax for Calc; T:mode-string-u | `parity/M03` |
| M04 | `N`: every field is a number, non-numbers are 0 | M:Formula syntax for Calc; F:org-table-make-reference; T:references/mode-string-N | `parity/M04` |
| M05 | `E`: empty fields are kept; `nan` in Calc, `""` in Lisp | M:Formula syntax for Calc; T:references/mode-string-E | `parity/M05` |
| M06 | `EN`: empty fields count as 0; `N` outranks `E` for a field | M:Formula syntax for Calc; T:references/mode-string-EN | `parity/M06` |
| M07 | `L`: literal interpolation in Lisp formulas | M:Emacs Lisp forms as formulas; T:references/mode-string-L, mode-string-EL | `parity/M07` |
| M08 | Without flags: empty field is `(0)` in Calc and `""` in Lisp; fields are wrapped in parentheses in Calc | F:org-table-make-reference; T:references/mode-string-none | `parity/M08` |
| M09 | Quoted `"$1"` with `E` compares against `"nan"` | M:Formula syntax for Calc; T:empty-field | `parity/M09` |
| M10 | `"$1..$7" == "[]"` detects an all-empty range | M:Formula syntax for Calc; T:empty-field | `parity/M10` |
| M11 | Mode letters are stripped from the format; what remains is a `format` string | F:org-table-eval-formula; P (`%d items` loses `t`) | `parity/M11` |
| M12 | Calc `'num` evaluation is used with `N` and without `E` | F:org-table-eval-formula | `parity/M12` |
| M13 | `org-calc-default-modes` supplies the default modes | F:defcustom; M:Formula syntax for Calc | `parity/M13` |

## 6. Result formatting

| ID | Behaviour | Source | Test |
|----|-----------|--------|------|
| F01 | `;%.2f` reformats `(string-to-number result)` | M:Formula syntax for Calc; F:org-table-eval-formula | `parity/F01` |
| F02 | A Calc error yields `#ERROR` and ignores the format | F:org-table-eval-formula (`(consp ev)`) | `parity/F02` |
| F03 | `org-table-formula-field-format` wraps every result | F:defcustom | `parity/F03` |
| F04 | Active timestamps in a result are made inactive | F:org-table-eval-formula; T:timestamps | `parity/F04` |
| F05 | Inactive timestamps in a Calc formula are activated and localised to "C" | F:org-table-eval-formula; W:org-hacks (dates computation) | `parity/F05` |
| F06 | Newlines are removed from a result | A:org-table-justify-field-maybe | `parity/F06` |
| F07 | `string("")` empties the field | M:Formula syntax for Calc | `parity/F07` |
| F08 | Symbolic Calc results are written verbatim (`1/0`, `x + 1`) | P; M:Advanced features (taylor table) | `parity/F08` |
| F09 | `f3` versus `f-3`, `+.0` idiom, `p20` | W:org-faq (table-high-precision, table-float-fraction) | `parity/F09` |

## 7. Lisp formulas

| ID | Behaviour | Source | Test |
|----|-----------|--------|------|
| L01 | A formula starting with `'(` is read and evaluated with dynamic binding | M:Emacs Lisp forms as formulas; F:org-table-eval-formula (`(eval (eval (read form)))`) | `parity/L01` |
| L02 | Fields are interpolated as strings; with `N` as numbers | M:Emacs Lisp forms as formulas; F:org-table-make-reference | `parity/L02` |
| L03 | Ranges are interpolated as space-separated elements | M:Emacs Lisp forms as formulas | `parity/L03` |
| L04 | A number result is printed with `number-to-string`; other non-strings with `%s`; a cons is `#ERROR` | F:org-table-eval-formula; T:lisp-return-value; P | `parity/L04` |
| L05 | An evaluation error yields `#ERROR` | F:org-table-eval-formula; P | `parity/L05` |
| L06 | `org-lookup-first`, `org-lookup-last`, `org-lookup-all` | M:Lookup functions; W:org-lookups; T:org-lookup-all | `parity/L06` |
| L07 | `org-table-current-dline` and friends are not meaningful; `@#` and `$#` are | M:Field coordinates in formulas | `parity/L07` |
| L08 | Lisp formula with duration flags formats a numeric result as a duration | F:org-table-eval-formula | `parity/L08` |
| L09 | `orgtbl-ascii-draw` and other helper functions | T:orgtbl-ascii-draw | `parity/L09` |

## 8. Durations

| ID | Behaviour | Source | Test |
|----|-----------|--------|------|
| D01 | `T`: `HH:MM:SS`; `U`: `HH:MM`; `t`: `org-table-duration-custom-format` | M:Durations and time values; T:duration | `parity/D01` |
| D02 | `org-table-duration-hour-zero-padding` | F:defcustom; F:org-table-time-seconds-to-string | `parity/D02` |
| D03 | Inputs `HH:MM[:SS]`, negative durations, plain numbers as seconds | M:Durations and time values; F:org-table-time-string-to-seconds | `parity/D03` |
| D04 | An empty Calc result stays empty | F:org-table-eval-formula | `parity/D04` |
| D05 | A formula that is only a duration literal is kept | F:org-table-eval-formula | `parity/D05` |
| D06 | Durations in ranges | F:org-table-eval-formula | `parity/D06` |
| D07 | Duration flags imply `N` | F:org-table-eval-formula | `parity/D07` |
| D08 | Timestamps are not durations | F:org-table-time-string-to-seconds | `parity/D08` |

## 9. Formula targets

| ID | Behaviour | Source | Test |
|----|-----------|--------|------|
| T01 | `$N=` column formula; `$<=`, `$>=` first and last column | M:Column formulas; F:org-table-recalculate | `parity/T01` |
| T02 | `@R$C=` field formula; `@>$2=`, `@<$<=` | M:Field and range formulas | `parity/T02` |
| T03 | `@R=` row formula | M:Field and range formulas; F:org-table-expand-lhs-ranges | `parity/T03` |
| T04 | `@R1$C1..@R2$C2=` range formula, also with first/last and hline anchors in the range | M:Field and range formulas; F:org-table-expand-lhs-ranges; W:org-hacks | `parity/T04` |
| T05 | `$name=` named field formula | M:Field and range formulas; T:named-field | `parity/T05` |
| T06 | A field formula takes priority over a column formula | M:Column formulas; T:formula-priority | `parity/T06` |
| T07 | Hline-relative target signals `Can't assign to hline relative reference` | F:org-table-recalculate; P | `parity/T07` |
| T08 | `$>=` over an existing `$N=` signals `tries to overwrite existing formula` | F:org-table-recalculate; P | `parity/T08` |
| T09 | Two field or range formulas for one field signal `Several field/range formulas try to set` | F:org-table-recalculate | `parity/T09` |
| T10 | A doubled definition in `#+TBLFM:` signals `Double definition` | F:org-table-get-stored-formulas | `parity/T10` |
| T11 | Formulas are applied in `string<` order of their targets; column formulas line by line before field formulas | F:org-table-recalculate; P | `parity/T11` |
| T12 | Only the first `#+TBLFM:` line is active | F:org-table-get-stored-formulas; T:org-table-calc-current-TBLFM | `parity/T12` |
| T13 | A column formula beyond the table creates columns; a field formula obeys `org-table-formula-create-columns` | F:org-table-recalculate; T:field-formula-outside-table; P | `parity/T13` |
| T14 | Unknown named field signals `Unknown field` | V:org-table-goto-field | `parity/T14` |

## 10. Column formula application

| ID | Behaviour | Source | Test |
|----|-----------|--------|------|
| C01 | Lines above the first hline that follows a data line are a header and are skipped | M:Column formulas; F:org-table-recalculate; T:simple-formula/* | `parity/C01` |
| C02 | Without such an hline every line is computed | F:org-table-recalculate | `parity/C02` |
| C03 | Later hlines do not exclude anything | M:Column formulas; T:simple-formula/with-grouping/* | `parity/C03` |
| C04 | With any `! $ ^ _ # *` mark, only `#` and `*` lines are computed, header included | M:Advanced features; F:org-table-recalculate; P | `parity/C04` |
| C05 | Lines marked `_ ^ ! $ /` are never computed by column formulas | F:org-table-recalculate | `parity/C05` |
| C06 | A header-only table (data line, hline, nothing below) computes the header | F:org-table-recalculate; T:single-rowgroup | `parity/C06` |

## 11. Evaluation order, iteration and self-reference

| ID | Behaviour | Source | Test |
|----|-----------|--------|------|
| I01 | A formula may read its own field (`$0;%.1f`, `$6=$>+$>>`) | M:Formula syntax for Calc; F:org-table-eval-formula | `parity/I01` |
| I02 | One pass reads fields as they are at that moment | M:Updating the table; F:org-table-recalculate | `parity/I02`; DIFF-1 |
| I03 | `C-u C-u C-c *` and `(org-table-recalculate 'iterate)` repeat until stable, at most 10 passes | M:Updating the table; F:org-table-iterate | `parity/I03` |
| I04 | Messages `Table was already stable`, `Convergence after N iterations`; error `No convergence after 10 iterations` | F:org-table-iterate | `parity/I04` |
| I05 | Mutually dependent formulas advance one sweep per pass | F:org-table-recalculate; P | `parity/I05` |
| I06 | `org-table-iterate-buffer-tables`, `org-table-recalculate-buffer-tables` | M:Updating the table; F | `parity/I06` |

## 12. Commands, return values and buffer effects

| ID | Behaviour | Source | Test |
|----|-----------|--------|------|
| U01 | `org-table-recalculate` returns non-nil when ALL is non-nil | F:org-table-recalculate; `org-test-table-target-expect` | `parity/U01` |
| U02 | The table is realigned unless NOALIGN | F:org-table-recalculate | `parity/U02` |
| U03 | Point stays in its field | C:org-table-save-field | `parity/U03` |
| U04 | Shrunk columns stay shrunk | F:org-table-recalculate; T:shrunk-columns | `parity/U04` |
| U05 | `org-table-calc-current-TBLFM` applies the `#+TBLFM:` line at point | F:org-table-calc-current-TBLFM; T | `parity/U05` |
| U06 | A table without `#+TBLFM:` is left alone | F:org-table-recalculate | `parity/U06` |
| U07 | An error stops the pass; fields computed before it stay written | F:org-table-recalculate; P | `parity/U07` |
| U08 | `org-table-formula-debug` shows the substitution history | M:Debugging formulas; F:org-table-eval-formula | `parity/U08` |
| U09 | Recalculating the current line only (`C-c *`) | M:Updating the table | `parity/U09` |
| U10 | Fields outside formula targets keep their text | F:org-table-recalculate | `parity/U10` |
| U11 | Works in `orgtbl-mode` buffers | `orgtbl-mode.el` | `parity/U11` |

## 13. Idioms from the field

| ID | Idiom | Source | Test |
|----|-------|--------|------|
| Q01 | `@>$3=vsum(@2..@-1)` column total | SO 6688075 (86 votes) | `parity/Q01` |
| Q02 | `$x=vsum(@1..@-1)`; `@>$2=vsum(@I..@II)` | SO 6688075 | `parity/Q02` |
| Q03 | `$3=vmean(@2..@-1)::$4=vsum(@2..@-1)` on a field target | SO 55785644 | `parity/Q03` |
| Q04 | `@>>>$3..@>>>$>=vsum(@I..II)::@>>$4..@>>$>=@-1-@-1$-1::@>$4..@>$>=(@-1/@-2$-1)*100;f1` | Emacs.SE 51303 | `parity/Q04` |
| Q05 | `@2$>..@>$>=$-1-@-1$-1` | Emacs.SE 70688 | `parity/Q05` |
| Q06 | `$1=@-1+1::@2$1=1` row numbering | W:org-faq | `parity/Q06` |
| Q07 | `$4=vmean($2..$3)::@5$2=vmean(@2$2..@4$2)` | W:org-spreadsheet-intro | `parity/Q07` |
| Q08 | `'(substring (number-to-string $pi) (round $4) (1+ (round $4)));N` | W:org-spreadsheet-intro | `parity/Q08` |
| Q09 | `'(concat "$1" ": " (number-to-string (/ (+ $3 $4) 2)));L` | W:org-spreadsheet-lisp-formulas | `parity/Q09` |
| Q10 | `'(mapconcat 'identity (delete-dups (list @2$1..@>$1 @2$2..@>$2)) " ")` | W:org-spreadsheet-lisp-formulas | `parity/Q10` |
| Q11 | `'(org-lookup-first $4 '(remote(rates,@2$2..@>$2)) '(remote(rates,@2$3..@>$3)))::$6=$5*$3` | W:org-lookups | `parity/Q11` |
| Q12 | `'(length (org-lookup-all "" '(@2$2..@-1$3) nil));E` | W:org-lookups | `parity/Q12` |
| Q13 | `$3=(date(<$2>)-date(<$1>))` | W:org-hacks | `parity/Q13` |
| Q14 | `@I$3..@>$>=if(@# >= $#, ($2 / subscr(@-I$2..@+I$2, @# + 1 - $#)) ^ (1 / ($# - 2)) - 1, string("")) +.0; f-3` | W:org-hacks | `parity/Q14` |
| Q15 | `@<$<..@>$>=remote(FOO, @$#$@#)` transposition | W:org-hacks | `parity/Q15` |
| Q16 | `$6=vsum($P1..$P3)::$7=10*$Tot/$max;%.1f::$at=vmean(@-II..@-I);%.1f` (manual grade table) | M:Advanced features | `parity/Q16` |
| Q17 | `$5=taylor($2,$4,$3);n3` (manual Taylor table) | M:Advanced features | `parity/Q17` |
| Q18 | `@2$3=$1+$2;T::@3$3=$1+$2;U::@4$3=$1+$2;t` (manual duration table) | M:Durations and time values | `parity/Q18` |
| Q19 | Manual Calc examples: `tan($1);Dp3s1`, `sin($1);Dp3%.1e`, `vmean($2..$7);EN`, `taylor($3,x=7,2)`, `if($1 < 20, teen, string(""))` | M:Formula syntax for Calc | `parity/Q19` |
| Q20 | `if(typeof(vmean($1..$7)) == 12, string(""), vmean($1..$7)); E` | M:Formula syntax for Calc | `parity/Q20` |
