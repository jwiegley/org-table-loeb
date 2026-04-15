# Compliance Gaps Implementation Plan

> **For agentic workers:** REQUIRED: Use superpowers:subagent-driven-development (if subagents available) or superpowers:executing-plans to implement this plan. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Achieve full behavioral parity between the loeb engine and classic `org-table-recalculate`, fixing all 10 compliance gaps while preserving the single-pass Lob evaluation architecture.

**Architecture:** All changes are localized to preprocessing (before matrix construction), closure internals (at thunk-force time), or post-processing (after matrix materialization). The Lob combinator (`org-table-loeb--matrix*`) and its `letrec`/`thunk-delay` core are never modified. Debug support uses a conditional wrapper closure pattern with zero overhead when disabled.

**Tech Stack:** Emacs Lisp, ERT test framework, org-table.el APIs (via `declare-function`), Nix flake for CI validation.

---

## Chunk 1: Parsing and Flag Fixes (Gaps 1-3)

### Task 1: Fix `@I..II` shorthand regex (Gap 1)

**Files:**
- Modify: `org-table-loeb.el:540` -- hline range regex in `--expand-hline-refs`
- Test: `test-org-table-loeb.el` (append)

- [ ] **Step 1: Write the failing test**

Append to `test-org-table-loeb.el`, before the final `(provide ...)`:

```elisp
(ert-deftest test-org-table-loeb/hline-range-shorthand ()
  "The @I..II shorthand (without second @) expands correctly."
  (let* ((table '(("Header" "x") hline ("10" "") ("20" "") hline ("" "")))
         (formulas '(("@3$2" . "vsum(@I..II)")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; @I..II = @I..@II = rows between first and second hline = rows 2,3
    ;; vsum(10,20) = 30
    (should (equal "30" (nth 1 (nth 4 result))))))
```

- [ ] **Step 2: Run test to verify it fails**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/hline-range-shorthand")'
```

Expected: FAIL -- the regex requires `@` before the right-side hline group.

- [ ] **Step 3: Fix the regex**

In `org-table-loeb.el`, line 540, change the hline range regex. The current pattern requires `@` before the second `[I]+` group. Make it optional with `@?`:

```elisp
;; OLD (line 540):
(while (string-match "@\\([I]+\\)\\([+-][0-9]+\\)?\\(\\$[0-9]+\\)?\\.\\.@\\([I]+\\)\\([+-][0-9]+\\)?\\(\\$[0-9]+\\)?" result)

;; NEW:
(while (string-match "@\\([I]+\\)\\([+-][0-9]+\\)?\\(\\$[0-9]+\\)?\\.\\.@?\\([I]+\\)\\([+-][0-9]+\\)?\\(\\$[0-9]+\\)?" result)
```

The only change is `\\.\\. @` becomes `\\.\\. @?`. Capture groups are unchanged.

- [ ] **Step 4: Run test to verify it passes**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/hline-range-shorthand")'
```

Expected: PASS

- [ ] **Step 5: Run full test suite for regressions**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  -f ert-run-tests-batch-and-exit
```

Expected: All 191+ tests pass.

- [ ] **Step 6: Commit**

```bash
git add org-table-loeb.el test-org-table-loeb.el
git commit -m "Fix @I..II shorthand: make second @ optional in hline range regex

The Org manual documents @I..II (without second @) as valid shorthand
for @I..@II. The hline range regex in --expand-hline-refs required a
literal @ before the right-side hline group, rejecting the shorthand.

Change \\.\\. @ to \\.\\. @? so both forms are accepted. Capture groups
and downstream logic are unchanged.

Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>"
```

---

### Task 2: Fix implicit column on range right endpoint (Gap 2)

**Files:**
- Modify: `org-table-loeb.el:144` -- `--parse-refs` range regex
- Modify: `org-table-loeb.el:1107` -- `--substitute-ranges` range regex
- Modify: `org-table-loeb.el:1142` -- `--substitute-ranges-lisp` range regex
- Test: `test-org-table-loeb.el` (append)

- [ ] **Step 1: Write the failing test**

```elisp
(ert-deftest test-org-table-loeb/range-implicit-column ()
  "Range @R1$C..@R2 inherits column from left side."
  (let* ((table '(("10" "a") ("20" "b") ("30" "c")))
         ;; @1$1..@3 means @1$1..@3$1 (column inherited from left)
         (formulas '(("@1$2" . "vsum(@1$1..@3)")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; vsum(10,20,30) = 60
    (should (equal "60" (nth 1 (nth 0 result))))))
```

- [ ] **Step 2: Run test to verify it fails**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/range-implicit-column")'
```

Expected: FAIL -- regex requires explicit `$C` on right side.

- [ ] **Step 3: Update regex in `--parse-refs` (line 144)**

```elisp
;; OLD (line 144):
(while (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)\\.\\.@\\([0-9]+\\)\\$\\([0-9]+\\)"
                     formula pos)
  (let ((r1 (string-to-number (match-string 1 formula)))
        (c1 (string-to-number (match-string 2 formula)))
        (r2 (string-to-number (match-string 3 formula)))
        (c2 (string-to-number (match-string 4 formula))))

;; NEW:
(while (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)\\.\\.@\\([0-9]+\\)\\(\\$\\([0-9]+\\)\\)?"
                     formula pos)
  (let ((r1 (string-to-number (match-string 1 formula)))
        (c1 (string-to-number (match-string 2 formula)))
        (r2 (string-to-number (match-string 3 formula)))
        (c2 (if (match-string 5 formula)
                (string-to-number (match-string 5 formula))
              c1)))
```

Key change: right-side `$C` is now optional group 4 wrapping group 5. When group 5 is nil, `c2` inherits from `c1`.

- [ ] **Step 4: Update regex in `--substitute-ranges` (line 1107)**

```elisp
;; OLD (line 1107):
(while (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)\\.\\.@\\([0-9]+\\)\\$\\([0-9]+\\)" result)
  (let ((r1 (match-string 1 result))
        (c1 (match-string 2 result))
        (r2 (match-string 3 result))
        (c2 (match-string 4 result)))

;; NEW:
(while (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)\\.\\.@\\([0-9]+\\)\\(\\$\\([0-9]+\\)\\)?" result)
  (let ((r1 (match-string 1 result))
        (c1 (match-string 2 result))
        (r2 (match-string 3 result))
        (c2 (or (match-string 5 result) c1)))
```

- [ ] **Step 5: Update regex in `--substitute-ranges-lisp` (line 1142)**

Same change as step 4, applied to the Lisp range substitution:

```elisp
;; OLD (line 1142):
(while (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)\\.\\.@\\([0-9]+\\)\\$\\([0-9]+\\)" result)
  (let ((r1 (match-string 1 result))
        (c1 (match-string 2 result))
        (r2 (match-string 3 result))
        (c2 (match-string 4 result)))

;; NEW:
(while (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)\\.\\.@\\([0-9]+\\)\\(\\$\\([0-9]+\\)\\)?" result)
  (let ((r1 (match-string 1 result))
        (c1 (match-string 2 result))
        (r2 (match-string 3 result))
        (c2 (or (match-string 5 result) c1)))
```

- [ ] **Step 6: Run test to verify it passes**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/range-implicit-column")'
```

Expected: PASS

- [ ] **Step 7: Run full test suite for regressions**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  -f ert-run-tests-batch-and-exit
```

Expected: All tests pass.

- [ ] **Step 8: Commit**

```bash
git add org-table-loeb.el test-org-table-loeb.el
git commit -m "Support implicit column on range right endpoint

The Org manual allows @2\$3..@5 where the right endpoint inherits
the column from the left side. The range regex required explicit \$C
on both sides.

Make the right-side \$C optional in --parse-refs, --substitute-ranges,
and --substitute-ranges-lisp. When absent, inherit from the left side.
The capture group for the right column shifts from group 4 to group 5.

Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>"
```

---

### Task 3: Propagate `:preprocessed` flag to `--build-deps` (Gap 3)

**Files:**
- Modify: `org-table-loeb.el:274-278` -- `--build-deps`, after `env0` construction
- Test: `test-org-table-loeb.el` (append)

- [ ] **Step 1: Write the failing test**

This is a subtle double-application bug. Test it by checking that formulas with named fields don't break when called through the full buffer path (where `:preprocessed` should be set):

```elisp
(ert-deftest test-org-table-loeb/preprocessed-flag-propagation ()
  "The :preprocessed flag propagates to --build-deps to avoid double substitution."
  ;; Use a named field formula that would break if name substitution ran twice.
  ;; The second application would try to substitute already-numeric $2 references.
  (org-table-loeb-install)
  (org-test-with-temp-text
   "| ! | name | val |
|---+------+-----|
|   |   aa |  10 |
|   |   bb |  20 |
#+TBLFM: $val=$val+0"
   (let ((org-table-formula-engine 'loeb))
     (goto-char (point-min))
     ;; Should not error -- if :preprocessed isn't propagated, the name
     ;; substitution runs twice and may corrupt the formula
     (org-table-recalculate 'all)
     (goto-char (org-table-begin))
     (let ((table (org-table-to-lisp)))
       ;; Values should pass through (10+0=10, 20+0=20)
       (should (equal "10" (string-trim (nth 2 (nth 2 table)))))
       (should (equal "20" (string-trim (nth 2 (nth 3 table)))))))))
```

- [ ] **Step 2: Run test to verify it passes or fails**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/preprocessed-flag-propagation")'
```

Note: This test may already pass because the double substitution is idempotent for simple cases. The fix is still correct to apply as a guard.

- [ ] **Step 3: Add `:preprocessed` propagation in `--build-deps`**

In `org-table-loeb.el`, after line 278 (after `env0` is built), add:

```elisp
;; OLD (lines 276-278):
        (env0 (list (cons :nrows nrows)
                    (cons :ncols ncols)
                    (cons :hline-positions hline-positions))))

;; NEW:
        (env0 (list (cons :nrows nrows)
                    (cons :ncols ncols)
                    (cons :hline-positions hline-positions))))
    ;; Propagate :preprocessed flag to prevent double name/first-last expansion
    (when (alist-get :preprocessed env)
      (push (cons :preprocessed t) env0))
```

- [ ] **Step 4: Run test and full suite**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  -f ert-run-tests-batch-and-exit
```

Expected: All tests pass.

- [ ] **Step 5: Commit**

```bash
git add org-table-loeb.el test-org-table-loeb.el
git commit -m "Propagate :preprocessed flag to --build-deps

When org-table-recalculate-loeb sets :preprocessed in env (because
--preprocess-stored-formulas already ran name/first-last expansion),
that flag was not propagated to the per-cell envs built in --build-deps.
This caused --preprocess-formula-safe to redundantly re-apply those
expansions.

Cons :preprocessed into env0 when the outer env has it set.

Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>"
```

---

## Chunk 2: Variable Checks and Compatibility (Gaps 7, 6, 4, 5, 8)

### Task 4: Detect old `&row` syntax (Gap 7)

**Files:**
- Modify: `org-table-loeb.el:1642` -- add `declare-function` and call in `--preprocess-stored-formulas`
- Test: `test-org-table-loeb.el` (append)

- [ ] **Step 1: Write the failing test**

```elisp
(ert-deftest test-org-table-loeb/old-row-syntax-error ()
  "Old &row syntax in formulas triggers an error."
  (org-table-loeb-install)
  (org-test-with-temp-text
   "| 10 | 20 |
#+TBLFM: $2=$1+&3"
   (let ((org-table-formula-engine 'loeb))
     (goto-char (point-min))
     (should-error (org-table-recalculate 'all)))))
```

- [ ] **Step 2: Run test to verify it fails**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/old-row-syntax-error")'
```

Expected: FAIL -- loeb currently ignores old `&` syntax (no error, formula just evaluates with `&3` as-is and errors in calc-eval instead of giving a clear deprecation message).

- [ ] **Step 3: Add the function call**

First, add `declare-function` near line 1864 (with the other declarations):

```elisp
(declare-function org-table--error-on-old-row-references "org-table" (eqlist))
```

Then, in `--preprocess-stored-formulas` (line 1642), add the check at the top of the function body before the `let`:

```elisp
(defun org-table-loeb--preprocess-stored-formulas (eqlist)
  ;; ... docstring unchanged ...
  ;; Detect deprecated &row syntax
  (org-table--error-on-old-row-references eqlist)
  (let (eqlcol eqlfield seen-fields)
    ;; ... rest unchanged ...
```

- [ ] **Step 4: Run test to verify it passes**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/old-row-syntax-error")'
```

Expected: PASS

- [ ] **Step 5: Run full test suite**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  -f ert-run-tests-batch-and-exit
```

- [ ] **Step 6: Commit**

```bash
git add org-table-loeb.el test-org-table-loeb.el
git commit -m "Detect deprecated &row syntax in loeb engine

The classic engine calls org-table--error-on-old-row-references to
detect the deprecated & syntax. Add the same call at the top of
--preprocess-stored-formulas so users get the same clear error.

Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>"
```

---

### Task 5: Fix column creation to only scan column formulas (Gap 6)

**Files:**
- Modify: `org-table-loeb.el:1603-1613` -- `--max-formula-column`
- Modify: `org-table-loeb.el:1615-1640` -- `--maybe-create-columns` (add 1000-col guard)
- Test: `test-org-table-loeb.el` (append)

- [ ] **Step 1: Write the failing test**

```elisp
(ert-deftest test-org-table-loeb/column-creation-only-col-formulas ()
  "Column creation only triggers for bare $N column formulas, not field formulas."
  ;; A field formula targeting @1$5 should NOT trigger column creation
  ;; when org-table-formula-create-columns is nil
  (let* ((table '(("10" "20")))
         (formulas '(("@1$5" . "$1+$2")))
         ;; --max-formula-column should return nil (no bare $N targets)
         (max-col (org-table-loeb--max-formula-column formulas)))
    ;; Field formula @1$5 should NOT be counted as a column formula target
    (should (null max-col))))

(ert-deftest test-org-table-loeb/column-creation-1000-limit ()
  "Column creation refuses to add more than 1000 columns."
  (let* ((table '(("10" "20")))
         ;; Request column 1500 via a column formula
         (formulas '(("$1500" . "42"))))
    (should-error
     (org-table-loeb--maybe-create-columns table 2 1500)
     :type 'user-error)))
```

- [ ] **Step 2: Run tests to verify they fail**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/column-creation-only-col-formulas\\|test-org-table-loeb/column-creation-1000-limit")'
```

Expected: First test FAILS (current code scans all targets including field formulas). Second test FAILS (no 1000-column limit).

- [ ] **Step 3: Fix `--max-formula-column` to only match bare `$N`**

```elisp
;; OLD (line 1610):
        (when (string-match "\\$\\([0-9]+\\)" target)

;; NEW:
        (when (string-match "\\`\\$\\([0-9]+\\)\\'" target)
```

The `\\`` and `\\'` anchors ensure only bare `$N` targets (column formulas) match, not `@3$5` (field formulas).

- [ ] **Step 4: Add 1000-column safety guard to `--maybe-create-columns`**

```elisp
;; OLD (lines 1620-1621):
  (let ((extra (- target-col ncols)))
    (if (<= extra 0)

;; NEW:
  (let ((extra (- target-col ncols)))
    (when (> target-col 1000)
      (user-error "Cannot create table wider than 1000 columns"))
    (if (<= extra 0)
```

- [ ] **Step 5: Run tests to verify they pass**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/column-creation")'
```

Expected: All column-creation tests pass.

- [ ] **Step 6: Run full test suite**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  -f ert-run-tests-batch-and-exit
```

- [ ] **Step 7: Commit**

```bash
git add org-table-loeb.el test-org-table-loeb.el
git commit -m "Fix column creation to only scan column formulas

--max-formula-column was scanning all formula targets including field
formulas like @3\$5. Only bare \$N column formula targets should
trigger column creation. Also add a 1000-column safety limit matching
the classic engine.

Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>"
```

---

### Task 6: Respect `org-table-formula-use-constants` (Gap 4)

**Files:**
- Modify: `org-table-loeb.el` -- add `defvar`, add helper, modify `--preprocess-stored-formulas` and `--preprocess-formula`
- Test: `test-org-table-loeb.el` (append)

- [ ] **Step 1: Write the failing test**

```elisp
(ert-deftest test-org-table-loeb/formula-use-constants-nil ()
  "When org-table-formula-use-constants is nil, constants are not substituted."
  (org-table-loeb-install)
  (org-test-with-temp-text
   "| ! | x |
|---+---|
|   | 1 |
#+TBLFM: $2=$x+1"
   (let ((org-table-formula-engine 'loeb)
         (org-table-formula-use-constants nil))
     (goto-char (point-min))
     ;; $x should still resolve to column name (x -> $2),
     ;; but constants like $pi should NOT be substituted
     (org-table-recalculate 'all)
     (goto-char (org-table-begin))
     (let ((table (org-table-to-lisp)))
       ;; $x = $2 (column named x), $2+1 = 1+1 = 2
       (should (equal "2" (string-trim (nth 1 (nth 2 table)))))))))
```

- [ ] **Step 2: Run test to establish baseline**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/formula-use-constants-nil")'
```

- [ ] **Step 3: Add `defvar` and helper function**

Near line 82 (with other `defvar` declarations), add:

```elisp
(defvar org-table-formula-use-constants)
(defvar org-table-formula-constants)
(defvar org-table-formula-constants-local)
(defvar org-table-column-names)
(defvar org-table-local-parameters)
```

Add the helper function before `--preprocess-stored-formulas` (around line 1640):

```elisp
(defun org-table-loeb--substitute-names-only (formula)
  "Substitute column names and local parameters in FORMULA.
Like `org-table-formula-substitute-names' but skips constants.
Used when `org-table-formula-use-constants' is nil."
  (let ((result formula))
    (when (bound-and-true-p org-table-column-names)
      (dolist (pair org-table-column-names)
        (setq result (replace-regexp-in-string
                      (concat "\\$" (regexp-quote (car pair)) "\\_>")
                      (concat "$" (cdr pair))
                      result t))))
    (when (bound-and-true-p org-table-local-parameters)
      (dolist (pair org-table-local-parameters)
        (setq result (replace-regexp-in-string
                      (concat "\\$" (regexp-quote (car pair)) "\\_>")
                      (cdr pair)
                      result t))))
    result))
```

- [ ] **Step 4: Modify `--preprocess-stored-formulas` step 1**

In `--preprocess-stored-formulas`, line 1659, wrap the name substitution call:

```elisp
;; OLD (line 1659):
      (let* ((rhs (org-table-formula-substitute-names
                   (org-table-formula-handle-first/last-rc (cdr eq))))

;; NEW:
      (let* ((rhs (let ((expanded (org-table-formula-handle-first/last-rc (cdr eq))))
                    (if (and (boundp 'org-table-formula-use-constants)
                             (null org-table-formula-use-constants))
                        (org-table-loeb--substitute-names-only expanded)
                      (org-table-formula-substitute-names expanded))))
```

- [ ] **Step 5: Modify `--preprocess-formula` step 2**

In `--preprocess-formula`, line 1213-1215, apply the same conditional:

```elisp
;; OLD (lines 1213-1215):
    (unless preprocessed
      (when (bound-and-true-p org-table-column-name-regexp)
        (setq result (org-table-formula-substitute-names result))))

;; NEW:
    (unless preprocessed
      (when (bound-and-true-p org-table-column-name-regexp)
        (setq result (if (and (boundp 'org-table-formula-use-constants)
                              (null org-table-formula-use-constants))
                         (org-table-loeb--substitute-names-only result)
                       (org-table-formula-substitute-names result)))))
```

- [ ] **Step 6: Run test and full suite**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  -f ert-run-tests-batch-and-exit
```

- [ ] **Step 7: Commit**

```bash
git add org-table-loeb.el test-org-table-loeb.el
git commit -m "Respect org-table-formula-use-constants

When org-table-formula-use-constants is nil, substitute only column
names and local parameters without including formula constants.
Add --substitute-names-only helper for this restricted substitution.

Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>"
```

---

### Task 7: Respect `org-table-formula-field-format` (Gap 5)

**Files:**
- Modify: `org-table-loeb.el` -- add `defvar`, modify `--make-calc-evaluator` and `--make-lisp-evaluator`
- Test: `test-org-table-loeb.el` (append)

- [ ] **Step 1: Write the failing test**

```elisp
(ert-deftest test-org-table-loeb/field-format ()
  "org-table-formula-field-format is applied to cell values."
  (org-table-loeb-install)
  (let ((classic-result nil)
        (loeb-result nil))
    (org-test-with-temp-text
     "| 3.14159 |   |
#+TBLFM: $2=$1+0"
     (let ((org-table-formula-engine 'classic)
           (org-table-formula-field-format "%.2f"))
       (goto-char (point-min))
       (org-table-recalculate 'all)
       (setq classic-result (buffer-substring-no-properties
                             (org-table-begin) (org-table-end)))))
    (org-test-with-temp-text
     "| 3.14159 |   |
#+TBLFM: $2=$1+0"
     (let ((org-table-formula-engine 'loeb)
           (org-table-formula-field-format "%.2f"))
       (goto-char (point-min))
       (org-table-recalculate 'all)
       (setq loeb-result (buffer-substring-no-properties
                          (org-table-begin) (org-table-end)))))
    (should (equal classic-result loeb-result))))
```

- [ ] **Step 2: Run test to verify it fails**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/field-format")'
```

Expected: FAIL -- loeb ignores field-format.

- [ ] **Step 3: Add `defvar`**

Near line 82, add:

```elisp
(defvar org-table-formula-field-format)
```

- [ ] **Step 4: Add formatting to `--make-calc-evaluator`**

In `--make-calc-evaluator`, inside the closure body (around line 1284), after `refs-resolved` is computed and each `(org-table-loeb--get ...)` call produces a value, we need to apply the format. The right place is in the `--get` function or right after a value is retrieved. However, the cleanest approach matching classic is to format the value at the point where individual cell values are read -- which happens inside the `(eval (read expr) t)` call.

The simplest insertion point is in `org-table-loeb--get` itself. Add a value-formatting wrapper. Create a helper:

```elisp
(defun org-table-loeb--maybe-format-field (value)
  "Apply `org-table-formula-field-format' to VALUE if appropriate.
VALUE is a cell value string.  Formatting applies only when the variable
is set and VALUE starts with a digit."
  (if (and (bound-and-true-p org-table-formula-field-format)
           (not (string-empty-p value))
           (string-match-p "\\`[0-9]" value))
      (format org-table-formula-field-format (string-to-number value))
    value))
```

Then, in `--make-calc-evaluator`, around line 1290 where `(org-table-loeb--get ...)` calls get evaluated, wrap the result. The most targeted approach: inside the closure, after the value is computed by eval, apply the format when the value originates from `--get`:

Actually, the classic engine applies field-format during the ref-substitution phase. In loeb, refs are substituted via `org-table-loeb--substitute-refs` which inserts `(org-table-loeb--get ...)` calls. The get calls are evaluated inside the closure. The simplest insertion is to have `--get` itself apply the formatting. Find `org-table-loeb--get` and modify its return value.

Find the `--get` function:

```elisp
;; In org-table-loeb--get, before returning the value, apply field format:
;; After retrieving `cell-value`:
(org-table-loeb--maybe-format-field cell-value)
```

- [ ] **Step 5: Run test and full suite**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  -f ert-run-tests-batch-and-exit
```

**IMPORTANT:** If existing tests break because field-format changes values unexpectedly, the formatting must only apply when the variable is bound and non-nil. Verify `org-table-formula-field-format` defaults to nil in standard Org config.

- [ ] **Step 6: Commit**

```bash
git add org-table-loeb.el test-org-table-loeb.el
git commit -m "Respect org-table-formula-field-format

Apply org-table-formula-field-format to cell values when reading them
for formula substitution. The classic engine applies this format to
numeric cell values. Add --maybe-format-field helper called from --get.

Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>"
```

---

### Task 8: Add timestamp handling (Gap 8)

**Files:**
- Modify: `org-table-loeb.el` -- add `defvar` for `org-ts-regexp`, modify evaluator closures
- Test: `test-org-table-loeb.el` (append)

- [ ] **Step 1: Write the failing test**

```elisp
(ert-deftest test-org-table-loeb/timestamp-active-to-inactive ()
  "Active timestamps in results are converted to inactive."
  (org-table-loeb-install)
  (let ((classic-result nil)
        (loeb-result nil))
    (org-test-with-temp-text
     "| [2025-01-15 Wed] | |
#+TBLFM: $2=$1"
     (let ((org-table-formula-engine 'classic))
       (goto-char (point-min))
       (org-table-recalculate 'all)
       (setq classic-result (buffer-substring-no-properties
                             (org-table-begin) (org-table-end)))))
    (org-test-with-temp-text
     "| [2025-01-15 Wed] | |
#+TBLFM: $2=$1"
     (let ((org-table-formula-engine 'loeb))
       (goto-char (point-min))
       (org-table-recalculate 'all)
       (setq loeb-result (buffer-substring-no-properties
                          (org-table-begin) (org-table-end)))))
    (should (equal classic-result loeb-result))))

(ert-deftest test-org-table-loeb/timestamp-inactive-to-active-for-calc ()
  "Inactive timestamps are converted to active for Calc parsing."
  (org-table-loeb-install)
  (let ((classic-result nil)
        (loeb-result nil))
    (org-test-with-temp-text
     "| [2025-01-15 Wed] |   |
#+TBLFM: $2=$1;T"
     (let ((org-table-formula-engine 'classic))
       (goto-char (point-min))
       (org-table-recalculate 'all)
       (setq classic-result (buffer-substring-no-properties
                             (org-table-begin) (org-table-end)))))
    (org-test-with-temp-text
     "| [2025-01-15 Wed] |   |
#+TBLFM: $2=$1;T"
     (let ((org-table-formula-engine 'loeb))
       (goto-char (point-min))
       (org-table-recalculate 'all)
       (setq loeb-result (buffer-substring-no-properties
                          (org-table-begin) (org-table-end)))))
    (should (equal classic-result loeb-result))))
```

- [ ] **Step 2: Run tests to verify they fail**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/timestamp")'
```

- [ ] **Step 3: Add `defvar` and timestamp helpers**

Near line 82, add:

```elisp
(defvar org-ts-regexp)
```

Add a helper function near the evaluator section:

```elisp
(defun org-table-loeb--deactivate-timestamps (result)
  "Convert active timestamps to inactive in RESULT string.
Active timestamps <...> become inactive [...] to prevent Org from
treating formula results as scheduled/deadline timestamps."
  (if (and (bound-and-true-p org-ts-regexp)
           (string-match org-ts-regexp result))
      (replace-regexp-in-string "<\\([^>]+\\)>" "[\\1]" result)
    result))

(defun org-table-loeb--activate-timestamps (value)
  "Convert inactive timestamps to active in VALUE for Calc parsing.
Inactive [YYYY-MM-DD ...] timestamps must be <...> for Calc to parse."
  (replace-regexp-in-string "\\[\\([0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}[^]]*\\)\\]"
                            "<\\1>" value))
```

- [ ] **Step 4: Apply timestamp conversions in `--make-calc-evaluator`**

In the closure body of `--make-calc-evaluator`, two changes:

**8b. Before time-to-seconds (around line 1304):** After the `value` is computed by `(eval (read expr) t)`, activate inactive timestamps. This must happen BEFORE the `org-table-loeb--time-to-seconds` call. Add in the `replacement` computation inside `save-match-data`:

```elisp
;; After getting `value` from eval, before time conversion:
(setq value (org-table-loeb--activate-timestamps value))
```

**8a. After the result is computed:** At the end of the closure, before returning:

```elisp
;; After calc-eval produces the result, deactivate any timestamps:
(setq result (org-table-loeb--deactivate-timestamps result))
```

**8c. Locale normalization:** Wrap the `calc-eval` call:

```elisp
;; Where calc-eval is called:
(let ((system-time-locale "C"))
  (calc-eval ...))
```

Apply the same `--deactivate-timestamps` call to the `--make-lisp-evaluator` closure return path.

- [ ] **Step 5: Run tests and full suite**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  -f ert-run-tests-batch-and-exit
```

- [ ] **Step 6: Commit**

```bash
git add org-table-loeb.el test-org-table-loeb.el
git commit -m "Add timestamp handling to match classic engine

Three changes matching classic engine behavior:
- Convert active timestamps to inactive in formula results
- Convert inactive timestamps to active before Calc parsing
- Normalize locale to \"C\" for consistent timestamp formatting

Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>"
```

---

## Chunk 3: Recalc Marks (Gap 9)

### Task 9: Implement recalc mark detection

**Files:**
- Modify: `org-table-loeb.el` -- add `--compute-marked-rows` function
- Test: `test-org-table-loeb.el` (append)

- [ ] **Step 1: Write the unit test for mark detection**

```elisp
(ert-deftest test-org-table-loeb/compute-marked-rows ()
  "Correctly detects # and * marks in column 1."
  (let* ((table '(("Header" "a") hline
                  ("# " "10") ("  " "20") ("* " "30")))
         (marks (org-table-loeb--compute-marked-rows table)))
    ;; Should find marks
    (should (car marks))  ; has-marks is non-nil
    (let ((marked (cdr marks)))
      ;; Row 2 has #, row 4 has *
      (should (equal ?# (gethash 2 marked)))
      (should (null (gethash 3 marked)))
      (should (equal ?* (gethash 4 marked))))))
```

- [ ] **Step 2: Run test to verify it fails**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/compute-marked-rows")'
```

Expected: FAIL -- function doesn't exist yet.

- [ ] **Step 3: Implement `--compute-marked-rows`**

Add near `--compute-special-rows` (around line 1585):

```elisp
(defun org-table-loeb--compute-marked-rows (table)
  "Compute recalc mark information from TABLE.
Returns a cons (HAS-MARKS . MARKED-ROWS) where HAS-MARKS is non-nil
if any marks exist, and MARKED-ROWS is a hash table mapping logical
row numbers to their mark character (\\=`#' or \\=`*')."
  (let ((marked-rows (make-hash-table :test 'eql))
        (has-marks nil)
        (logical-row 0))
    (dolist (row table)
      (unless (eq row 'hline)
        (cl-incf logical-row)
        (when (and (listp row)
                   (car row)
                   (stringp (car row)))
          (let ((cell (string-trim (car row))))
            (cond
             ((string= cell "#")
              (puthash logical-row ?# marked-rows)
              (setq has-marks t))
             ((string= cell "*")
              (puthash logical-row ?* marked-rows)
              (setq has-marks t)))))))
    (cons has-marks marked-rows)))
```

- [ ] **Step 4: Run test to verify it passes**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/compute-marked-rows")'
```

- [ ] **Step 5: Commit**

```bash
git add org-table-loeb.el test-org-table-loeb.el
git commit -m "Add --compute-marked-rows for recalc mark detection

New function scans column 1 for # and * recalc marks. Returns a cons
of (has-marks . hash-table) for use by the closure-selection logic.

Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>"
```

---

### Task 10: Wire recalc marks into closure selection and post-processing

**Files:**
- Modify: `org-table-loeb.el:1500-1528` -- `--make-cell-closure` column formula branch
- Modify: `org-table-loeb.el:1799-1850` -- `org-table-recalculate-loeb`
- Test: `test-org-table-loeb.el` (append)

- [ ] **Step 1: Write the failing integration test**

```elisp
(ert-deftest test-org-table-loeb/recalc-marks-hash ()
  "Only # and * marked rows get column formulas; # consumed after recalc."
  (org-table-loeb-install)
  (org-test-with-temp-text
   "| # | 10 |    |
|   | 20 |    |
| * | 30 |    |
#+TBLFM: $3=$2*2"
   (let ((org-table-formula-engine 'loeb))
     (goto-char (point-min))
     (org-table-recalculate 'all)
     (goto-char (org-table-begin))
     (let ((table (org-table-to-lisp)))
       ;; Row 1 (had #): $3 should be 20 (10*2), mark consumed
       (should (equal "20" (string-trim (nth 2 (nth 0 table)))))
       (should (equal "" (string-trim (nth 0 (nth 0 table)))))  ; # consumed
       ;; Row 2 (no mark): $3 should still be empty
       (should (equal "" (string-trim (nth 2 (nth 1 table)))))
       ;; Row 3 (has *): $3 should be 60 (30*2), mark persists
       (should (equal "60" (string-trim (nth 2 (nth 2 table)))))
       (should (equal "*" (string-trim (nth 0 (nth 2 table)))))))))

(ert-deftest test-org-table-loeb/recalc-marks-none ()
  "When no marks present, all rows get column formulas (existing behavior)."
  (org-table-loeb-install)
  (let ((classic-result nil)
        (loeb-result nil))
    (org-test-with-temp-text
     "| 10 |   |
| 20 |   |
#+TBLFM: $2=$1*2"
     (let ((org-table-formula-engine 'classic))
       (goto-char (point-min))
       (org-table-recalculate 'all)
       (setq classic-result (buffer-substring-no-properties
                             (org-table-begin) (org-table-end)))))
    (org-test-with-temp-text
     "| 10 |   |
| 20 |   |
#+TBLFM: $2=$1*2"
     (let ((org-table-formula-engine 'loeb))
       (goto-char (point-min))
       (org-table-recalculate 'all)
       (setq loeb-result (buffer-substring-no-properties
                          (org-table-begin) (org-table-end)))))
    (should (equal classic-result loeb-result))))
```

- [ ] **Step 2: Run tests to verify they fail**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/recalc-marks")'
```

- [ ] **Step 3: Wire marks into `org-table-recalculate-loeb`**

In `org-table-recalculate-loeb` (line 1799), after computing `special-rows` and before building `env`, add mark detection:

```elisp
;; After line 1824 (special-rows computation):
         (mark-info (org-table-loeb--compute-marked-rows table))
         (has-marks (car mark-info))
         (marked-rows (cdr mark-info))
         ;; Build env with preprocessed flag, special-rows, and marks
         (env (list (cons :preprocessed t)
                    (cons :special-rows special-rows)
                    (cons :has-marks has-marks)
                    (cons :marked-rows marked-rows))))
```

- [ ] **Step 4: Wire marks into `--make-cell-closure`**

In `--make-cell-closure` (line 1500), extract mark env keys and add the filter:

```elisp
;; After line 1509 (cycle-cells extraction):
         (has-marks (alist-get :has-marks env))
         (marked-rows (alist-get :marked-rows env))

;; Then modify the column formula condition at line 1525:
;; OLD:
                   (when (and (>= row first-data-row)
                              (not (and special-rows
                                        (gethash row special-rows))))
                     (cdr (assoc col-key formulas)))))

;; NEW:
                   (when (and (>= row first-data-row)
                              (not (and special-rows
                                        (gethash row special-rows)))
                              (or (not has-marks)
                                  (gethash row marked-rows)))
                     (cdr (assoc col-key formulas)))))
```

- [ ] **Step 5: Add `--consume-marks` and call it after render**

Add function near `--render-table`:

```elisp
(defun org-table-loeb--consume-marks (beg end)
  "Remove # recalc marks from column 1 between BEG and END.
Leave * marks intact.  Called after --render-table, before org-table-align."
  (save-excursion
    (goto-char beg)
    (while (re-search-forward "^[ \t]*|[ \t]*\\(#\\)[ \t]*|" end t)
      (replace-match " " nil nil nil 1))))
```

Call it in `org-table-recalculate-loeb`, after `--render-table` and before the align check:

```elisp
;; After render-table call:
        (save-excursion
          (goto-char beg)
          (delete-region beg end)
          (org-table-loeb--render-table result))
        ;; Consume # marks (leave * marks intact)
        (when has-marks
          (org-table-loeb--consume-marks beg (org-table-end)))
```

- [ ] **Step 6: Also wire marks into `--build-deps`**

Add the same mark filtering in `--build-deps` (line 340), for consistency with closure selection:

```elisp
;; In --build-deps column formula loop, line 340, add:
                  (unless (or (< current-row first-data-row)
                              (member cell field-targets)
                              (and special-rows
                                   (gethash current-row special-rows))
                              (and (alist-get :has-marks env)
                                   (not (gethash current-row
                                                 (alist-get :marked-rows env)))))
```

- [ ] **Step 7: Run tests and full suite**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  -f ert-run-tests-batch-and-exit
```

- [ ] **Step 8: Commit**

```bash
git add org-table-loeb.el test-org-table-loeb.el
git commit -m "Implement recalc marks (#/*) support

When # or * marks are present in column 1, only marked rows get
column formulas applied (field formulas always apply). After
recalculation, # marks are consumed and * marks persist.

When no marks exist, all rows get column formulas as before.

Mark detection is preprocessing, mark-aware closure selection is
O(1) hash lookup, and mark consumption is post-processing. The
single-pass Lob evaluation is unaffected.

Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>"
```

---

## Chunk 4: Formula Debugger (Gap 10)

### Task 11: Add debug wrapper infrastructure

**Files:**
- Modify: `org-table-loeb.el` -- add `defvar`, `--wrap-debug-closure`, `--emit-debug`
- Test: `test-org-table-loeb.el` (append)

- [ ] **Step 1: Write the unit test for the wrapper**

```elisp
(ert-deftest test-org-table-loeb/debug-wrapper-captures-result ()
  "Debug wrapper calls inner closure and captures result."
  (let* ((called nil)
         (inner (lambda (_matrix)
                  (setq called t)
                  "42"))
         (debug-info (list :cell "@1$1" :type "field"
                           :raw "21*2" :preprocessed "21*2"
                           :with-ranges "21*2" :substituted "21*2"))
         (wrapped (org-table-loeb--wrap-debug-closure inner debug-info)))
    ;; Call the wrapper
    (let ((result (funcall wrapped nil)))
      (should called)
      (should (equal "42" result)))))
```

- [ ] **Step 2: Run test to verify it fails**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/debug-wrapper")'
```

- [ ] **Step 3: Implement `--wrap-debug-closure` and `--emit-debug`**

Add `defvar` near line 82:

```elisp
(defvar org-table-formula-debug)
```

Add functions before `--make-cell-closure`:

```elisp
(defun org-table-loeb--emit-debug (debug-info result resolved-form)
  "Emit formula debug trace to *Messages* and *Substitution History*.
DEBUG-INFO is a plist with :cell, :type, :raw, :preprocessed,
:with-ranges, :substituted.  RESULT is the computed value.
RESOLVED-FORM is the formula with actual cell values substituted."
  (let* ((cell (plist-get debug-info :cell))
         (type (plist-get debug-info :type))
         (raw (plist-get debug-info :raw))
         (preprocessed (plist-get debug-info :preprocessed))
         (with-ranges (plist-get debug-info :with-ranges))
         (substituted (plist-get debug-info :substituted))
         (msg (format "subsequent for %s (%s):\n  Raw:          %s\n  After names:  %s\n  After ranges: %s\n  Substituted:  %s\n  Final:        %s\n  Result:       %s"
                      cell type raw preprocessed with-ranges substituted
                      (or resolved-form substituted) result)))
    (message "%s" msg)
    ;; Also append to *Substitution History* buffer
    (with-current-buffer (get-buffer-create "*Substitution History*")
      (goto-char (point-max))
      (insert msg "\n\n"))))

(defun org-table-loeb--wrap-debug-closure (closure debug-info)
  "Wrap CLOSURE to emit debug trace when forced.
DEBUG-INFO is a plist captured at closure-construction time.
Returns a new closure that calls CLOSURE and logs the trace."
  (let ((resolved-cell (list nil)))
    (lambda (the-matrix)
      (let ((result (funcall closure the-matrix resolved-cell)))
        (org-table-loeb--emit-debug debug-info result (car resolved-cell))
        result))))
```

- [ ] **Step 4: Run test to verify it passes**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/debug-wrapper")'
```

- [ ] **Step 5: Commit**

```bash
git add org-table-loeb.el test-org-table-loeb.el
git commit -m "Add formula debug wrapper infrastructure

New functions --wrap-debug-closure and --emit-debug implement the
conditional wrapper closure pattern. The wrapper calls the inner
closure exactly once, captures the result, and emits a debug trace
to *Messages* and *Substitution History*.

Not yet wired into the evaluators -- that's the next step.

Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>"
```

---

### Task 12: Wire debug into evaluators and `--make-cell-closure`

**Files:**
- Modify: `org-table-loeb.el:1230-1280` -- `--make-calc-evaluator` (accept `resolved-cell`, capture debug stages)
- Modify: `org-table-loeb.el:1451-1484` -- `--make-lisp-evaluator` (same)
- Modify: `org-table-loeb.el:1500-1540` -- `--make-cell-closure` (conditional wrapping)
- Test: `test-org-table-loeb.el` (append)

- [ ] **Step 1: Write the integration test**

```elisp
(ert-deftest test-org-table-loeb/debug-trace-integration ()
  "Formula debug produces trace output when enabled."
  (org-table-loeb-install)
  (org-test-with-temp-text
   "| 10 |   |
#+TBLFM: $2=$1*2"
   (let ((org-table-formula-engine 'loeb)
         (org-table-formula-debug t))
     (goto-char (point-min))
     ;; Kill existing *Substitution History* if any
     (when (get-buffer "*Substitution History*")
       (kill-buffer "*Substitution History*"))
     (org-table-recalculate 'all)
     ;; Check that debug output was produced
     (should (get-buffer "*Substitution History*"))
     (with-current-buffer "*Substitution History*"
       (should (> (buffer-size) 0))
       (should (string-match-p "Result:" (buffer-string)))))))

(ert-deftest test-org-table-loeb/debug-off-no-overhead ()
  "Formula debug produces no trace when disabled."
  (org-table-loeb-install)
  (org-test-with-temp-text
   "| 10 |   |
#+TBLFM: $2=$1*2"
   (let ((org-table-formula-engine 'loeb)
         (org-table-formula-debug nil))
     (goto-char (point-min))
     (when (get-buffer "*Substitution History*")
       (kill-buffer "*Substitution History*"))
     (org-table-recalculate 'all)
     ;; No debug buffer should be created
     (should-not (get-buffer "*Substitution History*"))
     ;; Result should still be correct
     (goto-char (org-table-begin))
     (let ((table (org-table-to-lisp)))
       (should (equal "20" (string-trim (nth 1 (nth 0 table)))))))))
```

- [ ] **Step 2: Run tests to verify they fail**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb/debug-trace\\|test-org-table-loeb/debug-off")'
```

- [ ] **Step 3: Modify `--make-calc-evaluator` to return debug stages and accept `resolved-cell`**

Change the function signature to accept an optional `debug-stages` mutable cell and have the closure accept an optional `debug-resolved-cell`:

```elisp
;; OLD signature (line 1230):
(defun org-table-loeb--make-calc-evaluator (formula env)

;; NEW signature:
(defun org-table-loeb--make-calc-evaluator (formula env &optional debug-stages)
```

After the existing `substituted` binding (around line 1279), capture debug info into the mutable cell if provided:

```elisp
         (substituted (org-table-loeb--substitute-refs with-ranges env)))
    ;; Capture intermediate forms for debug trace at closure-construction time
    (when debug-stages
      (setcar debug-stages
              (list :cell (format "@%d$%d" current-row current-col)
                    :type "calc"
                    :raw formula
                    :preprocessed preprocessed
                    :with-ranges with-ranges
                    :substituted substituted)))
```

Change the closure signature to accept the optional `debug-resolved-cell`:

```elisp
;; OLD closure (line 1281):
    (lambda (the-matrix)

;; NEW:
    (lambda (the-matrix &optional debug-resolved-cell)
```

Inside the closure body, after `refs-resolved` is computed but before `calc-eval`:

```elisp
;; Add inside the closure, after refs-resolved is built:
                 (when debug-resolved-cell
                   (setcar debug-resolved-cell refs-resolved))
```

- [ ] **Step 4: Modify `--make-lisp-evaluator` similarly**

Same pattern: add `&optional debug-stages` parameter, capture stages, add `&optional debug-resolved-cell` to the closure:

```elisp
;; NEW signature:
(defun org-table-loeb--make-lisp-evaluator (formula env &optional debug-stages)
```

After the `substituted` binding, capture:
```elisp
    (when debug-stages
      (setcar debug-stages
              (list :cell (format "@%d$%d" current-row current-col)
                    :type "lisp"
                    :raw formula
                    :preprocessed preprocessed
                    :with-ranges with-ranges
                    :substituted substituted)))
```

In the closure:
```elisp
    (lambda (the-matrix &optional debug-resolved-cell)
      (condition-case err
          (let* ((resolved ...))
            (when debug-resolved-cell
              (setcar debug-resolved-cell resolved))
            ...)))
```

- [ ] **Step 5: Wire debug wrapping in `--make-cell-closure`**

In `--make-cell-closure`, when a formula is found and `org-table-formula-debug` is on, create a `debug-stages` mutable cell, pass it to the evaluator, then use the captured stages for wrapping:

```elisp
;; OLD (lines 1533-1538):
     (formula
      (let ((env-with-pos (cons (cons :current-row row)
                                (cons (cons :current-col col) env))))
        (if (string-prefix-p "'(" formula)
            (org-table-loeb--make-lisp-evaluator formula env-with-pos)
          (org-table-loeb--make-calc-evaluator formula env-with-pos))))

;; NEW:
     (formula
      (let* ((env-with-pos (cons (cons :current-row row)
                                 (cons (cons :current-col col) env)))
             (debug-stages (when (bound-and-true-p org-table-formula-debug)
                             (list nil)))
             (closure (if (string-prefix-p "'(" formula)
                          (org-table-loeb--make-lisp-evaluator
                           formula env-with-pos debug-stages)
                        (org-table-loeb--make-calc-evaluator
                         formula env-with-pos debug-stages))))
        (if debug-stages
            (org-table-loeb--wrap-debug-closure closure (car debug-stages))
          closure)))
```

When `org-table-formula-debug` is nil: `debug-stages` is nil, evaluators skip stage capture, no wrapper applied. Zero overhead.

When non-nil: `debug-stages` is `(list nil)` -- a one-element mutable cell. The evaluator constructor populates it via `(setcar debug-stages ...)` with the real intermediate forms (`:raw`, `:preprocessed`, `:with-ranges`, `:substituted`). Then `--make-cell-closure` extracts `(car debug-stages)` and passes it to the wrapper. The wrapper's `resolved-cell` captures the final refs-resolved string at thunk-force time.

- [ ] **Step 6: Run tests and full suite**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  -f ert-run-tests-batch-and-exit
```

- [ ] **Step 7: Commit**

```bash
git add org-table-loeb.el test-org-table-loeb.el
git commit -m "Wire formula debugger into evaluators and cell closures

When org-table-formula-debug is non-nil, evaluator constructors
capture intermediate formula stages (raw, preprocessed, with-ranges,
substituted) into a mutable debug-stages cell. The closure is then
wrapped with --wrap-debug-closure, which also captures the final
refs-resolved form at thunk-force time via a resolved-cell.

When debug is off, no debug-stages cell is allocated, no wrapper is
applied, and closures take only the-matrix. Zero overhead.

Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>"
```

---

## Chunk 5: Final Validation

### Task 13: Byte-compile and nix check

- [ ] **Step 1: Byte-compile**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  --eval '(setq byte-compile-error-on-warn t)' \
  -L . -L /Users/johnw/db/org-mode/lisp \
  -f batch-byte-compile org-table-loeb.el
```

Fix any warnings before proceeding.

- [ ] **Step 2: Run full test suite**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L . -L /Users/johnw/db/org-mode/lisp -L /Users/johnw/db/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  -f ert-run-tests-batch-and-exit
```

All tests (190 existing + ~14 new) must pass.

- [ ] **Step 3: Run nix indentation check**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
for f in org-table-loeb.el test-org-table-loeb.el; do
  emacs -Q --batch --eval "
(progn
  (require 'cl-lib)
  (with-temp-buffer
    (insert-file-contents \"$f\")
    (let ((before (buffer-string)))
      (emacs-lisp-mode)
      (setq indent-tabs-mode nil)
      (indent-region (point-min) (point-max))
      (unless (string= before (buffer-string))
        (message \"Non-standard indentation in %s\" \"$f\")
        (kill-emacs 1)))))"
done
```

Fix any indentation issues. This matches the exact nix flake check method.

- [ ] **Step 4: Run checkdoc**

```bash
cd /Users/johnw/src/dot-emacs/lisp/org-table-loeb && \
emacs -Q --batch \
  -L /Users/johnw/db/org-mode/lisp \
  --eval '
(progn
  (require (quote checkdoc))
  (with-current-buffer (find-file-noselect "org-table-loeb.el")
    (let ((checkdoc-autofix-flag (quote never))
          (checkdoc-diagnostic-buffer "*checkdoc*"))
      (checkdoc-current-buffer t)
      (with-current-buffer (get-buffer-create "*checkdoc*")
        (goto-char (point-min))
        (while (and (not (eobp))
                    (looking-at "^\\(\\*\\*\\*\\|[[:space:]]*$\\)"))
          (forward-line 1))
        (unless (eobp)
          (princ (buffer-string) (function external-debugging-output))
          (kill-emacs 1))))))'
```

---

### Task 14: Update CLAUDE.md architecture docs

**Files:**
- Modify: `CLAUDE.md`

- [ ] **Step 1: Update the architecture section**

Add entries to the CLAUDE.md for the new functions and behaviors:

- Document `--compute-marked-rows` in the data structures section
- Document `--wrap-debug-closure` pattern in the extension points
- Document `--substitute-names-only` helper
- Document `--deactivate-timestamps` / `--activate-timestamps`
- Document `--consume-marks`
- Update the "Phase 2 Features" section to include:
  - Recalc marks (`#`/`*`) support
  - Formula debugger integration
  - Timestamp handling
  - `org-table-formula-use-constants` respect
  - `org-table-formula-field-format` respect

- [ ] **Step 2: Commit**

```bash
git add CLAUDE.md
git commit -m "Update CLAUDE.md with compliance gap documentation

Document new functions, data structures, and behaviors added for
full parity with the classic engine: recalc marks, formula debugger,
timestamp handling, and variable respect.

Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>"
```
