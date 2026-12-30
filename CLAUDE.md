# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

org-table-loeb is a **Löb-based lazy evaluation engine** for Org mode table formulas. It replaces the whole-table pass of `org-table-recalculate` with a dependency-resolving evaluation built on the Löb fixed-point combinator, while keeping the formula language of the classic engine bit-for-bit: it follows `org-table-eval-formula` step by step and reuses its helper functions.

This package is intended for inclusion in GNU Emacs as part of Org mode. See `ORG-NEWS` for the release notes entry.

The classic engine is the oracle. Where the two engines differ, loeb changes, unless the difference is listed in `docs/parity/intentional-differences.md`.

## Development Commands

All Emacs runs must be headless (`emacs -Q --batch`); never touch a running interactive session.

```bash
O=/path/to/org-mode

# Byte-compile, warnings are errors
emacs -Q --batch -L $O/lisp -L . --eval '(setq byte-compile-error-on-warn t)' \
      -f batch-byte-compile org-table-loeb.el

# Unit and parity tests
emacs -Q --batch -L $O/lisp -L $O/testing -L . -l org-test \
      -l test-org-table-loeb -f ert-run-tests-batch-and-exit

# Ihor Radchenko's differential harness (exit 1 on any divergence)
emacs -Q --batch -L $O/lisp -L $O/testing -L . -l scripts/compare-loeb.el

# Parity tests (one per inventory item), Org's own suite, fuzzer, benchmarks
emacs -Q --batch -L $O/lisp -L $O/testing -L . -l org-test \
      -l test-org-table-loeb-parity -f ert-run-tests-batch-and-exit
scripts/run-upstream-tests.sh $O
scripts/fuzz.sh $O 1 20000 500          # (fuzz-diff-show SEED) reproduces one
emacs -Q --batch -L $O/lisp -L . -l scripts/bench-engines.el
```

Remove `org-table-loeb.elc` after compiling, or tests load the stale file.
`nix flake check` runs compile, checkdoc, indent, relint, tests and fuzz; lefthook runs it on commit together with `scripts/check-perf.sh`.

## Architecture

### Pipeline of one recalculation

```
org-table-recalculate (advised)
└── org-table-loeb--recalculate-advice     dispatch: loeb, ALL non-nil, not iterate
    └── org-table-loeb--recalculate-table  buffer side: save field, shrunk columns, align, messages
        ├── org-table-loeb--table-at-point     org-table-to-lisp -> table struct (vector of lines)
        ├── org-table-loeb--plan               what classic would compute, in classic order
        │   ├── org-table-loeb--parse-formula      mode string -> spec struct
        │   ├── org-table-loeb--expand-lhs         range/row targets
        │   └── org-table-loeb--column-lines       header / marked-line rules
        ├── org-table-loeb--compute            dependency graph, SCCs, loeb, forcing
        │   ├── org-table-loeb--substitute         references -> values (through a getter)
        │   │   ├── org-table-loeb--range              org-table-get-range on the struct
        │   │   └── org-table-loeb--remote             cached org-table-get-remote-range
        │   ├── org-table-loeb--tarjan-scc         iterative Tarjan, finds the cycles
        │   ├── org-table-loeb--loeb               the combinator
        │   └── org-table-loeb--evaluate           Calc / Lisp, durations, format
        └── org-table-loeb--store              write results with org-table-justify-field-maybe
```

`org-table-iterate` is not reimplemented: with ALL = `iterate` or `(16)` the advice calls the original function, whose loop calls `(org-table-recalculate 'all)` and so comes back through the advice once per pass.

`org-table-loeb-recalculate` (TABLE FORMULAS-ALIST) is the buffer-free entry point; it binds the `org-table-analyze` variables from the list with `org-table-loeb--analyze-lisp`.

### The plan

`org-table-loeb--plan` mirrors the first half of `org-table-recalculate`: formulas sorted by `string<` of the target, names and first/last references substituted, column formulas applied line by line (header and recalc-mark rules), then field formulas, with the same errors (`Can't assign to hline relative reference`, `Several field/range formulas try to set`, column creation policy). It returns `(LINE COLUMN SPEC)` entries in **classic order**; that order is the reference for everything else. An error which classic would signal midway is kept as a trailing `(error . DATA)` entry, so that fields computed before it are still stored.

### Substitution through a getter

`org-table-loeb--substitute` is the substitution half of `org-table-eval-formula` (`@#`/`$#`, remote references, complex ranges, `$a..$b` ranges, same-row fields, in that order) with `org-table-make-reference` doing the value conversion. Fields are read through a `get` function and line lengths through `len`. The same code runs twice:

1. **Analysis**: `get` returns the current text and records which formula fields were read. That is the dependency graph. No separate reference parser exists, so the graph cannot disagree with evaluation.
2. **Evaluation**: `get` forces the thunk of the field read.

A formula that reads no other formula field keeps its substituted text from the analysis (`cache`).

### What a read returns

Inside the closure of field X, reading field Y gives:

| Y is | value |
|------|-------|
| not a formula target | its text |
| X itself | the value before X's formula: the previous node of that field, or its text |
| in X's cycle and later in classic order | its old text |
| later in classic order, and `org-table-loeb-resolve-forward-references` is nil | its old text |
| anything else | `thunk-force`, the new value |

The unit of computation is a **node**: one formula applied to one field, numbered in classic order. A field that is the target of several formulas (e.g. `$<<` and `$>` naming one column) has several nodes chained by `node-prev`; a reader gets the last node that classic would have applied by then (`resolve`). A field formula whose column may not be created is a *phantom* node: evaluated (it can signal), never stored, never read.

Thunks are forced in classic order, and the pass stops at the first error, as classic does. Before a node is forced, the nodes it reads are forced through an explicit stack, so a long forward chain does not hit `max-lisp-eval-depth`. Tarjan is only used to find cycles (`node-scc`, `org-table-loeb-cycles`).

Columns created by formulas do not exist for formulas that come earlier in classic order (`born`, `length-at`).

### Results

Values are normalized (`org-table-loeb--normalize`: newlines removed, trimmed) before other formulas read them, as classic reads them back from the buffer. A result containing `|` would change the table structure when stored; such a table is handed to the classic engine before anything is written.

## Key Data Structures

- `org-table-loeb--table`: `lines` (vector indexed by table line; `hline` or vector of field strings), `dline-numbers`, `remote-cache`, `goto` (move point to a field, for Lisp formulas), `line-count`, `lengths`.
- `org-table-loeb--spec`: parsed formula: `body`, `orig`, `format`, `calc-modes`, `numbers`, `keep-empty`, `lispp` (`t` or `literal`), `duration`, `duration-format`.
- In `--compute`: field index is `line * width + column - 1`; per-node vectors `node-cell`, `node-spec`, `node-prev`, `node-phantom`, `node-deps`, `node-cache`, `node-scc`, `node-state`, `node-error`, `node-raw`; per-field `last` (last node) and `born` (node that creates the field).

Line indices are table-relative buffer lines (as in `org-table-dlines`), so `org-table--descriptor-line` and `org-table-line-to-dline` are used unchanged.

## User Options

| Variable | Default | Meaning |
|----------|---------|---------|
| `org-table-formula-engine` | `loeb` | `loeb` or `classic` |
| `org-table-loeb-resolve-forward-references` | `t` | nil reproduces one classic pass exactly |
| `org-table-loeb-allow-cycles` | `t` | nil signals a `user-error` naming the cycle |

Every `defcustom` carries `:package-version` and `:safe`.

## Testing Patterns

- `test-org-table-loeb--compare-engines TEXT &optional ALL` runs both engines on a buffer and compares buffer text, error, and (when iterating) the final message.
- To pin loeb to classic single-pass output where forward references exist, bind `org-table-loeb-resolve-forward-references` to nil.
- Buffer-free tests call `org-table-loeb-recalculate` with a list table.
- Cycle errors: bind `org-table-loeb-allow-cycles` to nil and use `should-error ... :type 'user-error`.
- New behaviour gets a row in `docs/parity/feature-inventory.md` naming its test.

Probing classic behaviour: run each case in its own `emacs -Q --batch` under `timeout -s KILL`; classic loops forever on some inputs (a field whose text is a reference, `@II` naming the trailing hline).

## Task Master AI Instructions
**Import Task Master's development workflow commands and guidelines, treat as if import is in the main CLAUDE.md file.**
@./.taskmaster/CLAUDE.md
