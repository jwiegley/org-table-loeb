# org-table-loeb

I've been bothered by how Org mode evaluates table formulas for a while now.
The classic engine processes cells one at a time in a fixed order, so you
sometimes need multiple recalculation passes to converge on the right answer.
Circular references? They just blow the stack with no useful error message.

It turns out there's a surprisingly clean solution. The [Lob fixed-point
combinator](https://github.com/quchen/articles/blob/master/loeb-moeb.md) lets
you build a self-referential matrix where every cell is a closure that receives
the *final result matrix* as its argument. Wrap each one in a thunk for lazy
evaluation, and dependencies resolve themselves automatically -- each cell
computes exactly once.

Before evaluation, the engine builds an explicit dependency graph and runs
[Tarjan's SCC
algorithm](https://en.wikipedia.org/wiki/Tarjan%27s_strongly_connected_components_algorithm)
to detect cycles. If your formulas form a loop, you get a clear error message
listing the cells involved, not a stack overflow.

I wrote [an article about implementing Lob's theorem in Emacs
Lisp](https://newartisans.com/2025/05/implementing-loeb-emacs-lisp/) if you're
curious about the math behind it.

## Getting started

```elisp
(require 'org-table-loeb)
(org-table-loeb-install)
(setq org-table-formula-engine 'loeb)
```

Or toggle with `M-x org-table-loeb-mode`.

Recalculating an entire table (`C-u C-c C-c` or `C-u C-c *`) uses the Lob
engine. Single-cell recalculation still goes through the classic engine.

Here's an example:

```org
| Student  | Maths | Physics | Mean |
|----------+-------+---------+------|
| Bertrand |    13 |       9 |   11 |
| Henri    |    15 |      14 | 14.5 |
| Arnold   |    17 |      13 |   15 |
|----------+-------+---------+------|
| Means    |    15 |      12 |      |
#+TBLFM: $4=vmean($2..$3)::@5$2=vmean(@2$2..@4$2)::@5$3=vmean(@2$3..@4$3)
```

All three formulas resolve in a single pass with automatic dependency ordering.

## Building and testing

The project uses [Nix](https://nixos.org/) for reproducible builds:

```bash
nix develop          # development shell with all dependencies
nix build            # byte-compile with warnings-as-errors
nix flake check      # compile, lint, format check, and full test suite
lefthook install     # set up pre-commit hooks
```

To run tests manually (you'll need `org-test.el` from the Org source tree):

```bash
emacs -Q --batch \
  -L . -L /path/to/org-mode/lisp -L /path/to/org-mode/testing \
  -l org-table-loeb -l org-test -l test-org-table-loeb \
  -f ert-run-tests-batch-and-exit
```

### Formatting

Check that all files have standard Emacs indentation:

```bash
nix flake check      # includes indent check
```

Fix indentation in-place:

```bash
scripts/format.sh
```

### Benchmarks

```bash
scripts/check-perf.sh          # compare against baseline
scripts/check-perf.sh update   # regenerate baseline
```

### Coverage

```bash
scripts/run-coverage.sh        # generate lcov coverage report
scripts/check-coverage.sh      # verify coverage meets threshold
```

## License

Copyright (c) 2025-2026, John Wiegley. See [LICENSE.md](LICENSE.md).
