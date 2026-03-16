;;; bench.el --- Benchmarks for org-table-loeb  -*- lexical-binding: t; -*-

;;; Commentary:

;; Runs performance benchmarks and outputs JSON to stdout.
;; Usage:
;;   emacs -Q --batch -L . -L $ORG_MODE_SRC/lisp \
;;     -l scripts/bench.el

;;; Code:

(require 'benchmark)
(require 'cl-lib)
(require 'json)
(require 'org-table-loeb)

(defvar bench--results nil
  "Accumulator for benchmark results.")

(defun bench--record (name n form-fn)
  "Run FORM-FN N times and record timing under NAME."
  (garbage-collect)
  (let ((result (benchmark-run n (funcall form-fn))))
    (push (cons name
                `((iterations . ,n)
                  (total_time . ,(nth 0 result))
                  (time_per_run . ,(/ (nth 0 result) (float n)))
                  (gc_count . ,(nth 1 result))
                  (gc_time . ,(nth 2 result))))
          bench--results)))

(defun bench--make-table (nrows)
  "Build a test table with NROWS data rows and a formula column."
  (cons '("a" "b" "c")
        (cons 'hline
              (cl-loop for i from 1 to nrows
                       collect (list (number-to-string i)
                                     (number-to-string (* i 2))
                                     "")))))

(defun bench--run ()
  "Run all benchmarks and print JSON to stdout."
  (setq bench--results nil)

  ;; Reference parsing
  (bench--record "parse-refs-simple" 10000
    (lambda () (org-table-loeb--parse-refs "@2$3")))

  (bench--record "parse-refs-range" 10000
    (lambda () (org-table-loeb--parse-refs "@1$1..@5$3")))

  ;; Small table recalculation
  (let ((table (bench--make-table 10))
        (formulas '(("$3" . "$1+$2"))))
    (bench--record "recalculate-10-rows" 100
      (lambda () (org-table-loeb-recalculate table formulas))))

  ;; Larger table recalculation
  (let ((table (bench--make-table 100))
        (formulas '(("$3" . "$1+$2"))))
    (bench--record "recalculate-100-rows" 10
      (lambda () (org-table-loeb-recalculate table formulas))))

  ;; Output JSON to stdout
  (let ((json-encoding-pretty-print t)
        (output `((version . 1)
                  (benchmarks
                   . ,(mapcar (lambda (r)
                                (cons (intern (car r))
                                      (cdr r)))
                              (nreverse bench--results))))))
    (princ (json-encode output))
    (terpri)))

(bench--run)

;;; bench.el ends here
