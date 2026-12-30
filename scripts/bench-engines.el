;;; bench-engines.el --- Classic versus loeb engine timings  -*- lexical-binding: t; -*-

;;; Commentary:

;; Time whole-table recalculation with both engines on the same
;; buffers and print a Markdown table.
;;
;;   emacs -Q --batch -L /path/to/org-mode/lisp -L . \
;;     -l scripts/bench-engines.el
;;
;; Each case is a table as text and the way to bring it to its final
;; state.  For `all', both engines run one whole-table recalculation.
;; For `converge', the table has formulas reading fields computed
;; later: the classic engine has to iterate to reach the final table,
;; the loeb engine needs one recalculation; the script checks that
;; both arrive at the same table.
;;
;; Timings are the best of several runs, each on a fresh buffer, with
;; a garbage collection before each run.  Set BENCH_SCALE to a number
;; to multiply the table sizes, and BENCH_JSON to a file name to also
;; write the results as JSON.

;;; Code:

(require 'org)
(require 'org-table)
(require 'org-table-loeb)
(require 'cl-lib)
(require 'json)

(org-table-loeb-install)

(defvar bench-engines--scale
  (let ((s (getenv "BENCH_SCALE"))) (if s (string-to-number s) 1))
  "Factor applied to the number of lines of each table.")

(defun bench-engines--rows (n fn)
  "Return N table lines, the Ith built by calling FN with I."
  (mapconcat fn (number-sequence 1 n) "\n"))

(defun bench-engines--cases ()
  "Return the list of benchmark cases.
Each case is (NAME MODE TEXT) where MODE is `all' or `converge'."
  (let* ((k bench-engines--scale)
         (n (* 100 k))
         (big (* 1000 k))
         (header "| a | b | c | d |\n|---+---+---+---|\n"))
    (list
     (list "column formula, 10 lines" 'all
           (concat header
                   (bench-engines--rows
                    10 (lambda (i) (format "| %d | %d |  |  |" i (* 2 i))))
                   "\n#+TBLFM: $3=$1+$2"))
     (list (format "column formula, %d lines" n) 'all
           (concat header
                   (bench-engines--rows
                    n (lambda (i) (format "| %d | %d |  |  |" i (* 2 i))))
                   "\n#+TBLFM: $3=$1+$2"))
     (list (format "column formula, %d lines" big) 'all
           (concat header
                   (bench-engines--rows
                    big (lambda (i) (format "| %d | %d |  |  |" i (* 2 i))))
                   "\n#+TBLFM: $3=$1+$2"))
     (list (format "two dependent columns, %d lines" n) 'all
           (concat header
                   (bench-engines--rows
                    n (lambda (i) (format "| %d | %d |  |  |" i (* 2 i))))
                   "\n#+TBLFM: $3=$1+$2::$4=$3*2;%.1f"))
     (list (format "Lisp column formula, %d lines" n) 'all
           (concat header
                   (bench-engines--rows
                    n (lambda (i) (format "| %d | x%d |  |  |" i i)))
                   "\n#+TBLFM: $3='(concat $2 \"-\" $1)::$4='(* 2 $1);N"))
     (list (format "running total (reads line above), %d lines" n) 'all
           (concat header "| 0 | 0 | 0 |  |\n"
                   (bench-engines--rows
                    n (lambda (i) (format "| %d | %d |  |  |" i (* 2 i))))
                   "\n#+TBLFM: $3=@-1$3+$1::@2$3=0"))
     (list (format "column sums over %d lines" n) 'all
           (concat header
                   (bench-engines--rows
                    n (lambda (i) (format "| %d | %d | %d |  |" i (* 2 i) i)))
                   "\n|---+---+---+---|\n|  |  |  |  |"
                   "\n#+TBLFM: @>$1=vsum(@I..@II)::@>$2=vsum(@I..@II)"
                   "::@>$3=vmean(@I..@II)::@>$4=vsum(@>$1..@>$3)"))
     (list (format "share of total (range in every line), %d lines" n) 'all
           (concat header
                   (bench-engines--rows
                    n (lambda (i) (format "| %d | %d |  |  |" i (* 2 i))))
                   "\n#+TBLFM: $3=$1/vsum(@I$1..@>$1);%.4f"))
     (list (format "remote reference in every line, %d lines" n) 'all
           (concat "#+NAME: rates\n| k | v |\n|---+---|\n"
                   (bench-engines--rows
                    50 (lambda (i) (format "| r%d | %d |" i i)))
                   "\n\n" header
                   (bench-engines--rows
                    n (lambda (i) (format "| %d | %d |  |  |" i (* 2 i))))
                   "\n#+TBLFM: $3=$1*remote(rates, @2$2)"
                   "::$4=$2+vsum(remote(rates, @I$2..@>$2))"))
     (list (format "marked table with names, %d lines" n) 'all
           (concat "| ! | x | y | z |\n|---+---+---+---|\n"
                   "| $ | k=3 |  |  |\n"
                   (bench-engines--rows
                    n (lambda (i) (format "| # | %d | %d |  |" i (* 2 i))))
                   "\n#+TBLFM: $4=$x*$k+$y"))
     (list (format "durations, %d lines" n) 'all
           (concat header
                   (bench-engines--rows
                    n (lambda (i) (format "| %d:%02d | 0:%02d |  |  |"
                                          (% i 24) (% i 60) (% (* 7 i) 60))))
                   "\n#+TBLFM: $3=$1+$2;T::$4=$1+$2;t"))
     ;; Formulas reading fields which are computed later.
     (list (format "columns in reverse order, %d lines" n) 'converge
           (concat header
                   (bench-engines--rows
                    n (lambda (i) (format "| %d |  |  |  |" i)))
                   "\n#+TBLFM: $2=$3+1::$3=$4+1::$4=$1+1"))
     (list "chain of 8 columns in reverse order, 50 lines" 'converge
           (concat "| a | b | c | d | e | f | g | h | i |\n"
                   "|---+---+---+---+---+---+---+---+---|\n"
                   (bench-engines--rows
                    (* 50 k)
                    (lambda (i) (format "| %d |  |  |  |  |  |  |  |  |" i)))
                   "\n#+TBLFM: $2=$3+1::$3=$4+1::$4=$5+1::$5=$6+1"
                   "::$6=$7+1::$7=$8+1::$8=$9+1::$9=$1+1"))
     (list (format "totals used by lines above, %d lines" n) 'converge
           (concat header
                   (bench-engines--rows
                    n (lambda (i) (format "| %d | %d |  |  |" i (* 2 i))))
                   "\n|---+---+---+---|\n|  |  |  |  |"
                   "\n#+TBLFM: $3=$1/@>$1;%.4f::$4=$2/@>$2;%.4f"
                   "::@>$1=vsum(@I..@II)::@>$2=vsum(@I..@II)"))
     (list "field formulas chained upwards, 60 fields" 'converge
           (let ((m (* 60 k)))
             (concat (bench-engines--rows
                      m (lambda (i) (if (= i m) "| 1 |" "|  |")))
                     "\n#+TBLFM: "
                     (mapconcat (lambda (i) (format "@%d$1=@%d$1+1" i (1+ i)))
                                (number-sequence 1 (1- m)) "::")))))))

(defun bench-engines--run (text engine mode)
  "Bring the table in TEXT to its final state with ENGINE.
MODE is `all' or `converge'.  Return (SECONDS PASSES TABLE)."
  (with-temp-buffer
    (org-mode)
    (insert text)
    (goto-char (point-max))
    (re-search-backward "^[ \t]*|")
    (let ((org-table-formula-engine engine)
          (inhibit-message t)
          (message-log-max nil)
          (passes 0)
          start)
      (garbage-collect)
      (setq start (float-time))
      (if (eq mode 'all)
          (progn (org-table-recalculate 'all) (setq passes 1))
        ;; Recalculate until the table no longer changes, as
        ;; `org-table-iterate' does but without its limit of 10.
        (let ((last (buffer-string)) (stable nil))
          (while (not stable)
            (org-table-recalculate 'all)
            (cl-incf passes)
            (if (string= last (buffer-string))
                (setq stable t)
              (setq last (buffer-string))))))
      (list (- (float-time) start) passes (buffer-string)))))

(defun bench-engines--best (text engine mode runs)
  "Return the best of RUNS results of `bench-engines--run'.
TEXT, ENGINE and MODE are passed to it."
  (let (best)
    (dotimes (_ runs)
      (let ((result (bench-engines--run text engine mode)))
        (when (or (null best) (< (car result) (car best)))
          (setq best result))))
    best))

(defun bench-engines-main ()
  "Run every case and print the timings."
  (let ((results nil)
        (mismatch 0))
    (princ "| Case | Classic (ms) | Loeb (ms) | Speedup | Passes classic/loeb |\n")
    (princ "|------|-------------:|----------:|--------:|:-------------------:|\n")
    (pcase-dolist (`(,name ,mode ,text) (bench-engines--cases))
      ;; Warm up Calc and the units table outside the timings.
      (bench-engines--run text 'classic mode)
      (let* ((runs (if (> (length text) 20000) 3 5))
             (classic (bench-engines--best text 'classic mode runs))
             (loeb (bench-engines--best text 'loeb mode runs))
             (same (equal (nth 2 classic) (nth 2 loeb))))
        (unless same (cl-incf mismatch))
        (princ (format "| %s | %.2f | %.2f | %.2fx | %d/%d%s |\n"
                       name
                       (* 1000 (car classic)) (* 1000 (car loeb))
                       (/ (car classic) (car loeb))
                       (nth 1 classic) (nth 1 loeb)
                       (if same "" " MISMATCH")))
        (push `(,(intern name)
                (mode . ,(symbol-name mode))
                (classic_ms . ,(* 1000 (car classic)))
                (loeb_ms . ,(* 1000 (car loeb)))
                (speedup . ,(/ (car classic) (car loeb)))
                (classic_passes . ,(nth 1 classic))
                (loeb_passes . ,(nth 1 loeb))
                (same_table . ,(if same t :json-false)))
              results)))
    (let ((file (getenv "BENCH_JSON")))
      (when (and file (not (string-empty-p file)))
        (let ((json-encoding-pretty-print t))
          (with-temp-file file
            (insert (json-encode
                     `((emacs . ,emacs-version)
                       (org . ,(org-version))
                       (scale . ,bench-engines--scale)
                       (cases . ,(nreverse results))))
                    "\n")))))
    (kill-emacs (if (zerop mismatch) 0 1))))

(when noninteractive (bench-engines-main))

;;; bench-engines.el ends here
