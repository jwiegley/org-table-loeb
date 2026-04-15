# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

org-table-loeb is a **Löb-based lazy evaluation engine** for Org mode table formulas. It replaces Org's traditional iterative formula evaluation with a functional approach using the Löb fixed-point combinator, providing automatic dependency resolution, memoization via thunks, and explicit cycle detection via Tarjan's algorithm.

This package is intended for inclusion in GNU Emacs as part of Org mode. See `ORG-NEWS` for the release notes entry.

## Development Commands

### Byte Compilation

```bash
emacs -batch -L . -f batch-byte-compile org-table-loeb.el
```

### Running Tests

Tests require `org-test.el` from the Org mode repository:

```bash
# From Org mode source directory with org-test.el available
emacs -batch -L /path/to/org-mode/lisp -L /path/to/org-mode/testing \
      -L . -l org-test -l test-org-table-loeb \
      -f ert-run-tests-batch-and-exit
```

Interactive testing:
```elisp
(load-file "test-org-table-loeb.el")
(ert "test-org-table-loeb/")  ; Run all tests
(ert "test-org-table-loeb/recalculate-mixed-ranges")  ; Run specific test
```

## Architecture

### The Löb Combinator Core

The central abstraction is `org-table-loeb--matrix*` which implements the Löb fixed-point combinator:

1. Each table cell becomes a **closure** of type `(matrix -> value)`
2. The `letrec` binding creates a self-referential matrix where each closure receives the **final result matrix** as input
3. `thunk-delay` wraps each closure, providing lazy evaluation and automatic memoization
4. When any cell is accessed via `thunk-force`, it computes once and caches

This approach ensures each cell computes exactly once regardless of how many cells reference it.

### Hybrid Evaluation Strategy

The implementation uses a hybrid approach (documented in Commentary):

1. **Parse** table and formulas into closure matrix
2. **Build explicit dependency graph** for cycle detection before evaluation
3. **Detect cycles** via Tarjan's strongly connected components algorithm
4. **Apply Löb** for memoized evaluation within DAG regions
5. (Reserved) Fall back to iteration for SCCs with convergent formulas

### Formula Preprocessing Pipeline

`org-table-loeb--preprocess-formula` implements a **six-stage ordered pipeline**:

```
Raw Formula
    ↓
[1] org-table-convert-refs-to-rc        A3, B1:C5 → @3$1, @1$2..@5$3
    (if org-table-use-standard-references is set)
    ↓
[2] org-table-formula-substitute-names   $NAME, @NAME → $N, @N
    ↓
[3] org-table-loeb--expand-first-last-refs    @<, @>, $<, $> → @N, $N
    ↓
[4] org-table-loeb--expand-remote-refs   remote(table, ref) → value
    ↓
[5] org-table-loeb--expand-hline-refs    @I, @II, @-I → @N
    ↓
[6] org-table-loeb--expand-relative-refs    @0, @+N, @-N → @N
    ↓
Absolute @R$C References
```

**Order is critical**: Each stage assumes prior stages are complete. Key ordering constraints:

1. **Excel refs first**: Must convert A3 → @3$1 before any other processing
2. **Named fields before remote refs**: $NAME → $3 before remote refs so remote(table, $name) works correctly
3. **First/last refs before remote refs**: @> → @5 before remote refs so remote(table, @>$1) works correctly
4. **Remote refs before hline refs**: Resolve cross-table references to values before hline expansion
5. **Hline expansion before relative refs**: `@-I` (hline before current row) must not be confused with `@-N` (N rows before current)

### Row Mapping System

**Problem**: Hlines exist in table structure but aren't data rows. Org's logical row numbers (used in formulas) skip hlines, but the matrix includes them.

**Solution**: `org-table-loeb--build-row-map` creates a hash table mapping logical row numbers (1-based, as used in `@R$C` references) to matrix indices (0-based, including hline positions).

This indirection is used by `org-table-loeb--get` to correctly access matrix positions when formulas reference cells.

### Integration with org-table.el

Integration uses **around advice** on `org-table-recalculate` rather than patching. This allows the package to work as a standalone add-on without modifying Org mode source.

**Key components**:
- `org-table-formula-engine`: Customization variable (`'classic` or `'loeb`)
- `org-table-loeb--recalculate-advice`: Around advice that intercepts when loeb is enabled
- `org-table-loeb-mode`: Interactive command to toggle the engine

**When advice triggers**: The loeb engine is used when ALL conditions are met:
1. `org-table-formula-engine` is `'loeb`
2. `all` argument is non-nil (recalculate entire table)
3. `all` is not `'iterate` or `'(16)` (which trigger iteration mode)

Single-cell recalculation always uses the classic engine.

**Advice registration**: Users must call `(org-table-loeb-install)` after loading to install the advice. Full setup:

```elisp
(require 'org-table-loeb)
(org-table-loeb-install)
(setq org-table-formula-engine 'loeb)  ; or use M-x org-table-loeb-mode
```

## Key Data Structures

### Environment Alist (`env`)

Passed through preprocessing and evaluation:

| Key | Value | Purpose |
|-----|-------|---------|
| `:current-row` | integer | Current cell row (1-based logical) |
| `:current-col` | integer | Current cell column (1-based) |
| `:nrows` | integer | Total data rows (excluding hlines) |
| `:ncols` | integer | Total columns |
| `:hline-positions` | list | Logical row numbers where hlines occur |
| `:row-map` | hash-table | Logical row → matrix index mapping |
| `:special-rows` | hash-table/nil | Rows with special markers (`! $ ^ _ /`), skipped by column formulas |
| `:recalc-rows` | hash-table/nil | Rows with `#` or `*` marks; when non-nil only these get column formulas |
| `:preprocessed` | boolean | When t, skip duplicate name/first-last expansion in formula preprocessing |
| `:cycle-cells` | hash-table/nil | Cells in SCCs during iteration mode; return initial values to break cycles |

### Hline Range Semantics

In ranges like `@I..@II`:
- **Start** of range: First row **after** that hline (`+1`)
- **End** of range: Last row **before** that hline (the hline position itself, no offset)

This matches Org's semantics where `@I..@II` means "data rows between first and second hline".

## Critical Function Relationships

### Main Entry Point

```
org-table-recalculate (advised)
└── org-table-loeb--recalculate-advice    Around advice dispatcher
    ├── org-table-analyze                  (Org's table metadata setup)
    ├── org-table-loeb--iterate            Iterate until convergence (C-u C-u C-c *)
    │   └── org-table-recalculate-loeb     (repeated with allow-cycles)
    └── org-table-recalculate-loeb         Main loeb entry point
        ├── org-table-get-stored-formulas         Get raw formulas from buffer
        ├── org-table-loeb--preprocess-stored-formulas  LHS/RHS expansion
        ├── org-table-loeb--compute-special-rows  Detect special row markers
        ├── org-table-loeb--compute-recalc-rows   Detect # and * recalc marks
        ├── org-table-loeb--maybe-create-columns  Pad table if formulas need more cols
        └── org-table-loeb-recalculate            Core evaluation
            ├── org-table-loeb--build-row-map         Create row indirection
            ├── org-table-loeb--find-hline-positions  Locate separators
            ├── org-table-loeb--build-deps            Build dependency graph
            │   └── org-table-loeb--preprocess-formula  (for each formula target)
            ├── org-table-loeb--detect-cycles         Tarjan's SCC
            │   └── org-table-loeb--tarjan-scc
            ├── org-table-loeb--make-cell-closure  Create per-cell evaluator
            │   ├── org-table-loeb--make-calc-evaluator  (calc formulas)
            │   └── org-table-loeb--make-lisp-evaluator  (formulas with ' prefix)
            ├── org-table-loeb--matrix             Apply Löb and force all
            │   └── org-table-loeb--matrix*        The Löb combinator
            └── org-table-loeb--display-debug-log  Show debug info if enabled
```

### Two Evaluation Modes

**Calc formulas** (default): Processed by `calc-eval` after reference substitution. Ranges become Calc vectors like `[10, 20, 30]`.

**Lisp formulas** (prefix `'(`): Evaluated directly via `eval`. Support `@#` (current row) and `$#` (current column) special variables.

## Extension Points

### Adding New Special References

1. Create expansion function in preprocessing section
2. Insert in `org-table-loeb--preprocess-formula` pipeline at correct position
3. Update `org-table-loeb--parse-refs` if refs can appear in formula targets
4. Add tests covering the new syntax

### Phase 2 Features (Implemented)

The following advanced features are now supported:

**Excel-style References (A3, B1:C5)**
- Controlled by `org-table-use-standard-references` variable
- Converted to @R$C format via `org-table-convert-refs-to-rc` (from org-table.el)
- Happens first in preprocessing pipeline before any other expansions

**Named Fields ($NAME, @NAME)**
- Uses `org-table-column-names` and `org-table-local-parameters` populated by `org-table-analyze`
- Substituted via `org-table-formula-substitute-names` (from org-table.el)
- Column names from rows marked with `!`
- Local parameters from rows marked with `$`
- Named fields from rows marked with `_` or `^`

**Remote References (remote(tablename, ref))**
- Implemented via `org-table-loeb--expand-remote-refs`
- Uses `org-table-get-remote-range` (from org-table.el) to resolve cross-table references
- Errors are caught and returned as #ERROR: messages
- Resolved early in pipeline (before name substitution) to handle remote named fields

### Adding Evaluation Backends

Replace or wrap `org-table-loeb--make-calc-evaluator` to support alternative backends (e.g., Maxima, Python). The closure interface `(matrix -> value-string)` must be preserved.

### Iteration/Convergence Mode

Implemented via `org-table-loeb--iterate`. Triggered by `C-u C-u C-c *` (or `all = 'iterate`). When cycles exist, `org-table-loeb--allow-cycles` is bound to t, causing SCC cells to return their initial values (breaking the cycle). The table is recalculated repeatedly until the buffer content stabilizes or the iteration limit (default 10) is reached.

### Recalc Marks

When any row's first cell contains a special marker (`! $ ^ _ # *`), the table enters "marked mode". In this mode, column formulas only apply to rows with `#` or `*` in the first cell. Detected by `org-table-loeb--compute-recalc-rows` and enforced in both `--build-deps` and `--make-cell-closure`.

### Formula Debug Mode

When `org-table-formula-debug` is non-nil, both evaluators (`--make-calc-evaluator` and `--make-lisp-evaluator`) push debug entries to `org-table-loeb--debug-log` during evaluation. After evaluation completes, `org-table-loeb--display-debug-log` shows each entry in `*Substitution History*` with y-or-n prompting, matching the classic engine's behavior.

## Testing Patterns

### Test Categories

1. **Loeb Core** (`test-org-table-loeb/matrix-*`): Verify combinator with hand-crafted closures
2. **Dependency Parsing** (`test-org-table-loeb/parse-refs-*`, `detect-cycles-*`): Reference extraction and Tarjan
3. **Formula Parsing** (`test-org-table-loeb/parse-formulas`): TBLFM line parsing
4. **Integration** (`test-org-table-loeb/recalculate-*`): Full table recalculation scenarios
5. **Parity** (`test-org-table-loeb/parity-*`): Compare loeb vs classic engine output on identical tables
6. **Special Rows** (`test-org-table-loeb/special-row-*`, `recalc-marks-*`): Row marker handling
7. **Debug** (`test-org-table-loeb/debug-*`): Formula debug log collection

### Testing Closures Directly

For unit testing the Löb combinator, create closures that reference each other:

```elisp
(let* ((row-map (make-hash-table :test 'equal))
       (matrix (list (list (lambda (_) "10")
                           (lambda (m) (org-table-loeb--get 1 1 m row-map))))))
  (puthash 1 0 row-map)
  (org-table-loeb--matrix matrix))
```

### Testing Cycle Detection

Use `should-error` with `:type 'user-error`:

```elisp
(should-error
 (org-table-loeb-recalculate table circular-formulas)
 :type 'user-error)
```

### Testing Special References

Create realistic tables with hlines and verify both formula expansion and final values:

```elisp
(let* ((table '(("Header") hline ("10") ("20") hline ("Sum" "")))
       (formulas '(("@4$2" . "vsum(@I$1..@II$1)")))
       (result (org-table-loeb-recalculate table formulas)))
  (should (equal (nth 1 (nth 5 result)) "30")))
```

## Task Master AI Instructions
**Import Task Master's development workflow commands and guidelines, treat as if import is in the main CLAUDE.md file.**
@./.taskmaster/CLAUDE.md
