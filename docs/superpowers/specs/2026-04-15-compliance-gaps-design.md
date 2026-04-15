# Compliance Gaps Design: Full Parity with Classic Engine

## Context

A deep review of `org-table-loeb.el` against the Org manual (`org.texi` @chapter Tables) and the reference implementation (`org-table.el`) identified 10 compliance gaps. This spec covers fixes for all 10 to achieve full behavioral parity with the classic engine while preserving the single-pass Lob evaluation architecture.

The Lob engine's value proposition is that each cell evaluates exactly once via lazy thunks (`thunk-delay` in a self-referential `letrec` matrix). All changes in this spec preserve that property: preprocessing happens before matrix construction, evaluation happens inside closures during `thunk-force`, and post-processing happens after the matrix is materialized.

## Approach

Approach 2 (conditional wrapper closures) was selected. The formula debugger uses a decorator pattern: a `--wrap-debug-closure` function wraps evaluator closures only when `org-table-formula-debug` is non-nil. Zero overhead when debug is off. All other gaps are addressed through localized preprocessing, variable checks, or closure-construction-time filtering.

## Gap Inventory

| # | Gap | Category | Risk |
|---|-----|----------|------|
| 1 | `@I..II` shorthand regex | Bug fix | Low |
| 2 | Implicit column on range right endpoint | Bug fix | Low |
| 3 | `:preprocessed` not propagated to `--build-deps` | Bug fix | Low |
| 4 | `org-table-formula-use-constants` ignored | Variable check | Low |
| 5 | `org-table-formula-field-format` ignored | Variable check | Low |
| 6 | Column creation asymmetry | Variable check | Low |
| 7 | Old `&row` syntax not detected | Variable check | Low |
| 8 | Timestamp handling missing | Variable check | Medium |
| 9 | Recalc marks (`#`/`*`) not supported | Architecture | Medium |
| 10 | Formula debugger not integrated | Architecture | Medium |

---

## Section 1: Parsing and Flag Fixes (Gaps 1-3)

### Gap 1: `@I..II` shorthand

**File**: `org-table-loeb.el`
**Location**: `--expand-hline-refs`, line 540
**Current regex** (range pattern):
```
@\\([I]+\\)\\([+-][0-9]+\\)?\\(\\$[0-9]+\\)?\\.\\.@\\([I]+\\)\\([+-][0-9]+\\)?\\(\\$[0-9]+\\)?
```

**Problem**: The `\\.\\. @` requires a literal `@` before the right-side hline group. The Org manual documents `@I..II` (without second `@`) as valid shorthand.

**Fix**: Change `\\.\\. @` to `\\.\\. @?` making the second `@` optional. Capture groups and downstream logic remain unchanged since they reference the `[I]+` group, not the `@`.

### Gap 2: Implicit column on range right endpoint

**File**: `org-table-loeb.el`
**Locations**:
- `--substitute-ranges` (line 1107) -- Calc range expansion
- `--substitute-ranges-lisp` (line 1142) -- Lisp range expansion
- `--parse-refs` (line 144) -- dependency extraction

**Current regex**:
```
@\\([0-9]+\\)\\$\\([0-9]+\\)\\.\\.@\\([0-9]+\\)\\$\\([0-9]+\\)
```

**Problem**: Requires explicit `$C` on both endpoints. The Org manual allows `@2$3..@5` (column inherited from left side) and `@2..@5` (column defaults to current).

**Fix**: Make the right-side `$C` optional. The new regex wraps the right-side column in an optional group:
```
@\\([0-9]+\\)\\$\\([0-9]+\\)\\.\\.@\\([0-9]+\\)\\(\\$\\([0-9]+\\)\\)?
```

**Capture group shift**: This changes the right-side column from group 4 to group 5 (group 4 is now the optional `\($C\)?` wrapper). All three locations must update their `(match-string 4 ...)` calls for `c2` to `(match-string 5 ...)`:
- `--substitute-ranges` (line 1107): `(match-string 4 ...)` -> `(match-string 5 ...)`
- `--substitute-ranges-lisp` (line 1142): same change
- `--parse-refs` (line 144): same change

When the right-side column capture (group 5) is nil:
- If the left side has an explicit column, inherit it (e.g., `@2$3..@5` means column 3 from row 2 to 5)
- This matches classic engine's `org-table-get-range` defaulting behavior

**Out of scope**: The `@R..@R` case (both columns absent, e.g., `@2..@5`) is not addressed by this change since the left-side `$C` remains required. This is acceptable because `@R..@R` without any column specifier is an unusual edge case that the classic engine resolves using the current evaluation context; the loeb engine does not have an equivalent buffer-position context during preprocessing. If needed, this can be added later by also making the left-side `$C` optional and defaulting both to `:current-col` from env.

Apply the same regex change to all three locations. In `--parse-refs`, when the right column (group 5) is nil, use the left column for dependency tracking.

### Gap 3: `:preprocessed` flag propagation

**File**: `org-table-loeb.el`
**Locations**:
- `--make-env` definition (line 229)
- `--build-deps` env construction (lines 289, 306, 344)

**Problem**: `--build-deps` constructs per-cell env objects via `--make-env` without propagating `:preprocessed` from the outer env. This causes `--preprocess-formula-safe` to redundantly re-apply name substitution and first/last expansion on already-preprocessed formulas.

**Fix** (simpler alternative, avoids changing `--make-env` API): In `--build-deps`, after constructing `env0` at line 276, cons the `:preprocessed` flag from the outer `env` parameter directly:

```elisp
;; At line 276, after env0 is built:
(when (alist-get :preprocessed env)
  (push (cons :preprocessed t) env0))
```

This propagates the flag without touching `--make-env`'s signature. The three per-cell `--make-env` calls at lines 289, 306, and 344 already append `env0`'s entries into their result via the existing `nrows`/`ncols`/`hline-positions` parameters drawn from `env0`. The `:preprocessed` entry rides along automatically.

This is preferred over adding an `extra-env` parameter to `--make-env` because it avoids changing a utility function's API for a single boolean flag.

---

## Section 2: Variable Checks and Compatibility (Gaps 4-8)

### Gap 4: `org-table-formula-use-constants`

**File**: `org-table-loeb.el`
**Locations**:
- `--preprocess-stored-formulas` (line 1659)
- `--preprocess-formula` step 2 (line 1215)

**Problem**: `org-table-formula-substitute-names` is called unconditionally. It handles both named fields and constants in one pass. When `org-table-formula-use-constants` is nil, constants should not be substituted.

**Fix**: Add `defvar` for `org-table-formula-use-constants`. When the variable is nil, skip the `org-table-formula-substitute-names` call and instead perform a targeted substitution of only column names and parameters using `org-table-column-names` and `org-table-local-parameters` directly. When non-nil (the default `'ask`), call `org-table-formula-substitute-names` as today.

Implementation: write a helper `org-table-loeb--substitute-names-only` that performs name-to-column mapping without constant substitution. The approach: iterate over `org-table-column-names` (populated by `org-table-analyze`) and `org-table-local-parameters`, replacing `$name` references with `$N` column numbers. This is a subset of what `org-table-formula-substitute-names` does -- it skips the constant lookup in `org-table-formula-constants` and `org-table-formula-constants-local`. The helper uses a simple `dolist` over the name alists with `replace-regexp-in-string`, avoiding the need to replicate the full regex machinery of `org-table-formula-substitute-names`.

### Gap 5: `org-table-formula-field-format`

**File**: `org-table-loeb.el`
**Locations**:
- `--make-calc-evaluator` (line 1230) -- where cell values are retrieved for Calc substitution
- `--make-lisp-evaluator` (line 1454) -- where cell values are retrieved for Lisp substitution

**Problem**: Classic engine applies this format string to cell values when reading them for formula substitution. Loeb ignores it.

**Fix**: Add `defvar` for `org-table-formula-field-format`. Inside the closures returned by `--make-calc-evaluator` and `--make-lisp-evaluator`, after retrieving a cell value via `org-table-loeb--get` and before substituting it into the formula, apply:

```elisp
(when (and org-table-formula-field-format
           (string-match-p "\\`[0-9]" value))
  (setq value (format org-table-formula-field-format
                       (string-to-number value))))
```

This happens inside the closure (at thunk-force time) because it depends on the actual cell value. It is a formatting operation on retrieved values, not a structural change to the Lob combinator.

### Gap 6: Column creation asymmetry

**File**: `org-table-loeb.el`
**Locations**:
- `--max-formula-column` (line 1603)
- `--maybe-create-columns` (line 1615)

**Problem**: `--max-formula-column` scans ALL formula targets for `$N` patterns, including field formula targets like `@3$5`. Classic only creates columns for column formulas (bare `$N`). Classic also has a 1000-column safety limit.

**Fix**:
1. In `--max-formula-column`, filter to only consider targets matching `^\$[0-9]+$` (bare column targets, no `@` prefix).
2. Add a 1000-column safety guard in `--maybe-create-columns`, matching classic's limit.

### Gap 7: Old `&row` syntax detection

**File**: `org-table-loeb.el`
**Location**: `--preprocess-stored-formulas` (early in the function)

**Problem**: Classic calls `org-table--error-on-old-row-references` to detect deprecated `&` syntax. Loeb doesn't.

**Fix**: Add `declare-function` for `org-table--error-on-old-row-references`. Call it at the top of `--preprocess-stored-formulas` with the full formula list, before any other processing. This produces the same clear deprecation error as classic.

### Gap 8: Timestamp handling

**File**: `org-table-loeb.el`
**Locations**:
- `--make-calc-evaluator` closure body (value preparation and result post-processing)
- `--make-lisp-evaluator` closure body (same)

**Problem**: Three missing timestamp behaviors:
1. Active timestamps in results not converted to inactive
2. Inactive timestamps in cell values not converted to active for Calc parsing
3. No locale normalization during timestamp formatting

**Fix** (three sub-parts):

**8a. Active-to-inactive in results**: After a closure evaluates and produces a result string, check if it contains an active timestamp matching `org-ts-regexp`. If so, replace `<` with `[` and `>` with `]` to make it inactive. Add as a post-processing step in both evaluator closure return paths.

```elisp
(when (string-match org-ts-regexp result)
  (setq result (replace-regexp-in-string "<\\([^>]+\\)>" "[\\1]" result)))
```

**8b. Inactive-to-active for Calc**: Before passing cell values to `calc-eval`, convert inactive timestamps `[...]` to `<...>` so Calc can parse them. Add to the value-preparation logic inside `--make-calc-evaluator`. **Ordering**: This conversion must happen BEFORE the existing `org-table-loeb--time-to-seconds` call (lines 1304-1317) so that `[2025-01-15 Wed]` becomes `<2025-01-15 Wed>` before any time-value parsing attempts.

**8c. Locale normalization**: Wrap `calc-eval` calls (and any `format-time-string` calls) with:

```elisp
(let ((system-time-locale "C"))
  (calc-eval ...))
```

Add `defvar` for `org-ts-regexp` (defined in `org.el`). Add `declare-function` for any org timestamp utilities used.

---

## Section 3: Recalc Marks (Gap 9)

### Overview

The classic engine uses `#` and `*` marks in column 1 to control which rows get column formulas applied. When marks are present, only marked rows are recalculated. `#` marks are consumed after recalculation; `*` marks persist. Field formulas always apply regardless of marks.

### Design

**Phase 1 -- Mark detection** (before the Lob pass):

New function `org-table-loeb--compute-marked-rows`:

```elisp
(defun org-table-loeb--compute-marked-rows (table)
  "Compute recalc mark information from TABLE.
Returns a cons (HAS-MARKS . MARKED-ROWS) where HAS-MARKS is non-nil
if any marks exist, and MARKED-ROWS is a hash table mapping logical
row numbers to their mark character (#, *, or nil)."
  ...)
```

Scans column 1 of each data row for `#` and `*` characters (matching classic's check at org-table.el line 2994). Returns a cons of `(has-marks . marked-rows-hash)`. Called from `org-table-recalculate-loeb` alongside `--compute-special-rows`. Results passed through env as `:has-marks` and `:marked-rows`.

**Phase 2 -- Closure filtering** (at closure-construction time):

In `--make-cell-closure`, the column-formula branch gains one additional condition:

```elisp
(when (and col-formula
          (not (gethash current-row special-rows))
          (> current-row first-data-row)
          (or (not has-marks)              ;; no marks = all rows
              (gethash current-row marked-rows)))  ;; NEW
  ...)
```

Field formulas are NOT filtered -- they always apply, matching classic behavior. Only the column-formula application path checks marks.

When a row lacks a mark and `has-marks` is true, that row gets an identity closure (returns current cell value) for column formula positions. The Lob combinator still builds the full matrix; the identity closures simply short-circuit to the initial value.

**Phase 3 -- Mark consumption** (after the Lob pass):

After `org-table-recalculate-loeb` writes results back to the buffer, scan for `#` marks in column 1 and clear them. Leave `*` marks intact. This matches classic's behavior where `#` is consumed and `*` persists.

```elisp
(defun org-table-loeb--consume-marks (table-begin table-end)
  "Remove # recalc marks from column 1 between TABLE-BEGIN and TABLE-END.
Leave * marks intact."
  ...)
```

Called at the end of `org-table-recalculate-loeb`, after results are written back by `--render-table` but BEFORE `org-table-align` (which may shift buffer positions). The function operates on the post-render, pre-align buffer state.

**Interaction between marks and special rows**: A row with `#` in column 1 that also matches the special-row pattern (`_^!$/`) is treated as a special row first -- the special-row check in `--make-cell-closure` fires before the marks check. This matches classic behavior where special rows are always excluded from column formulas regardless of marks.

### Impact on architecture

- **Single-pass preserved**: Mark detection is preprocessing (before matrix). Mark consumption is post-processing (after matrix). The closure-selection adds one O(1) hash lookup.
- **Public API unaffected**: `org-table-loeb-recalculate` (programmatic API) operates on table lists without marks. `:has-marks` defaults to nil, so all rows get formulas.
- **Iteration mode**: During `--iterate`, marks are detected once before the first pass. The `#` marks are consumed only after the final converged pass, not between iterations.

---

## Section 4: Formula Debugger (Gap 10)

### Overview

The classic engine's debugger (toggled by `C-c {`, controlled by `org-table-formula-debug`) shows a step-by-step trace of each formula's evaluation: the raw formula, substitution stages, and the final result.

### Design (Approach 2: Conditional Wrapper Closures)

**Core function -- `org-table-loeb--wrap-debug-closure`**:

```elisp
(defun org-table-loeb--wrap-debug-closure (closure debug-info)
  "Wrap CLOSURE to emit debug trace when forced.
DEBUG-INFO is a plist captured at closure-construction time:
  :cell      - cell coordinate string (e.g., \"@3$2\")
  :type      - formula type (\"column\" or \"field\")
  :raw       - raw formula before any processing
  :preprocessed - formula after name/first-last substitution
  :with-ranges  - formula after range expansion
  :substituted  - formula after all ref substitution (symbolic form)
Returns a new closure that calls CLOSURE and logs the trace.
The :substituted stage contains the formula with symbolic ref-substitution
markers, not actual cell values. To show the final resolved form with actual
values (matching classic engine's debug output), the wrapper captures the
refs-resolved string from inside the closure via a shared mutable cell."
  (let ((resolved-cell (list nil)))
    (lambda (the-matrix)
      (let ((result (funcall closure the-matrix resolved-cell)))
        (org-table-loeb--emit-debug debug-info result (car resolved-cell))
        result))))
```

**Capturing debug info** (at closure-construction time):

In `--make-calc-evaluator` and `--make-lisp-evaluator`, accept an optional `debug-stages` parameter (a one-element list used as a mutable cell). When non-nil, the `let*` bindings populate it with intermediate formula strings:

```elisp
;; In --make-calc-evaluator, within the let*:
(when debug-stages
  (setcar debug-stages
          (list :cell cell-key
                :type formula-type
                :raw original-formula
                :preprocessed preprocessed
                :with-ranges with-ranges
                :substituted substituted)))

;; Inside the closure body (at thunk-force time), after refs are resolved
;; but before calc-eval, capture the final resolved form:
(when resolved-cell
  (setcar resolved-cell refs-resolved))
```

The `resolved-cell` parameter is a one-element mutable list passed from the debug wrapper into the closure. When debug is off, `resolved-cell` is nil and the `when` is a no-op. When debug is on, it captures the formula with actual cell values substituted in, which `--emit-debug` displays as the "Final" stage. This means the evaluator closures accept an optional `resolved-cell` parameter (defaulting to nil) in addition to `debug-stages`.

**Wiring in `--make-cell-closure`**:

```elisp
(let* ((debug-stages (when org-table-formula-debug (list nil)))
       (closure (if lisp-p
                    (org-table-loeb--make-lisp-evaluator ... debug-stages)
                  (org-table-loeb--make-calc-evaluator ... debug-stages))))
  (if debug-stages
      (org-table-loeb--wrap-debug-closure closure (car debug-stages))
    closure))
```

When `org-table-formula-debug` is nil: `debug-stages` is nil, evaluator functions skip all debug capture, no wrapper is applied. Zero overhead.

When `org-table-formula-debug` is non-nil: one extra list allocation per cell, intermediate strings captured in the lexical scope, wrapper applied. Debug output is emitted when each thunk is forced.

**`org-table-loeb--emit-debug`**:

Formats the trace to match classic engine's output style. Uses `message` for `*Messages*` output. Optionally populates a `*Substitution History*` buffer (matching classic's behavior when `org-table-formula-debug` shows a buffer).

```
Subsequent for @3$2 (column $2):
  Raw:          vsum(@I..@II)
  After names:  vsum(@I..@II)
  After ranges: vsum([10, 20, 30])
  Substituted:  vsum([10, 20, 30])  (symbolic)
  Final:        vsum([10, 20, 30])  (with cell values)
  Result:       60
```

The "Substituted" stage shows the symbolic form captured at closure-construction time. The "Final" stage shows the formula with actual cell values resolved (captured inside the thunk via `resolved-cell`). For most formulas these are identical, but they differ when formulas reference other computed cells.

### Impact on architecture

- **Zero overhead when off**: No wrapper, no debug-stages allocation, no extra `let` bindings.
- **Single-pass preserved**: The wrapper calls the inner closure exactly once and logs the result. Each thunk is still forced at most once.
- **Public API**: Debug output fires whenever `org-table-formula-debug` is non-nil, regardless of whether the programmatic or buffer API is used. This matches classic.

---

## Implementation Order

Changes are ordered so each builds on the previous and the test suite stays green at each step:

1. **Gaps 1-3**: Parsing and flag fixes (foundation, enables correct preprocessing)
2. **Gap 7**: Old `&row` detection (one-liner, no dependencies)
3. **Gap 6**: Column creation asymmetry (small, localized)
4. **Gap 4**: `org-table-formula-use-constants` (preprocessing pipeline)
5. **Gap 5**: `org-table-formula-field-format` (evaluation pipeline)
6. **Gap 8**: Timestamp handling (evaluation pipeline, depends on 5 being wired up)
7. **Gap 9**: Recalc marks (architectural, independent of 1-8)
8. **Gap 10**: Formula debugger (architectural, independent of 1-9)
9. **Tests**: Add tests for each gap, including parity tests against classic engine
10. **Update CLAUDE.md**: Remove "experimental" caveats, document full parity

## Files Modified

- `org-table-loeb.el` -- all implementation changes
- `test-org-table-loeb.el` -- new tests for each gap
- `CLAUDE.md` -- architecture documentation updates

## Verification

1. Byte-compile clean: `emacs -batch -L . -f batch-byte-compile org-table-loeb.el`
2. All existing 190 tests pass (no regressions)
3. New tests for each gap pass
4. Parity tests: for each gap, run the same table through both classic and loeb engines and compare results
5. `nix flake check` passes (indent, checkdoc, relint, byte-compile, tests, fuzz)
6. Pre-commit hooks pass (coverage >= 60%, benchmarks within threshold)
