# Baseline (2026-12-29, commit f90f334)

- ERT: 204 tests, 204 expected, 0 unexpected (Emacs 31.1.50, org-mode fork fe5791b9e).
- Byte-compile: 9 warnings, all obsolete `when-let`.
- `scripts/compare-loeb.el` (Ihor Radchenko harness): 10 of 10 cases DIVERGE.

```
iter-convergent              DIVERGE
   classic=(("100" "99"))
   loeb   =(("100" ""))
iter-divergent               DIVERGE
   classic=(("10" ""))
   loeb   =(("0" ""))
f-neg-1                      DIVERGE
   classic=(("5" "1.3"))
   loeb   =(("5" "1.25"))
f-neg-2                      DIVERGE
   classic=(("5" "2.50"))
   loeb   =(("5" "2.5"))
bare-row-range               DIVERGE
   classic=(("10") ("20") ("30") ("50"))
   loeb   =(("10") ("20") ("30") ("#ERROR: Expected a number"))
end-col-omitted              DIVERGE
   classic=(("1" "2" "3") ("4" "5" "6") ("0" "0" "21"))
   loeb   =(("1" "2" "3") ("4" "5" "6") ("0" "0" "5"))
rel-range-end-col            DIVERGE
   classic=(("1" "2" "3") ("4" "5" "6") ("0" "0" "15"))
   loeb   =(("1" "2" "3") ("4" "5" "6") ("0" "0" "4"))
self-ref-dollar-gt           DIVERGE
   classic=(("1" "2" "3" "4" "5" "5"))
   loeb   =(("1" "2" "3" "4" "5" ""))
L-flag-substring             DIVERGE
   classic=(("hello world" "0" "5" "hello"))
   loeb   =(("hello world" "0" "5" "#ERROR: Wrong type argument: integerp, \"0\""))
E-nan-if                     DIVERGE
   classic=(("1" "" ""))
   loeb   =(("1" "" "nan"))
```
