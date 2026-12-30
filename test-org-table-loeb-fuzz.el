;;; test-org-table-loeb-fuzz.el --- Fuzz tests for org-table-loeb  -*- lexical-binding: t; -*-

;; Copyright (C) 2025 Free Software Foundation, Inc.

;; Author: John Wiegley <johnw@gnu.org>

;; This file is part of GNU Emacs.

;; GNU Emacs is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; GNU Emacs is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with GNU Emacs.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Property-based / fuzz tests for the Löb table engine.
;; These tests generate random inputs and verify invariants hold.

;;; Code:

(require 'org-table-loeb)
(require 'org-test)
(require 'cl-lib)
(require 'org)

;;; Helpers

(defun fuzz--random-int (min max)
  "Return a random integer in [MIN, MAX]."
  (+ min (random (1+ (- max min)))))

(defun fuzz--random-table (nrows ncols)
  "Generate a random table with NROWS data rows and NCOLS columns.
Values are random integers 1-100.  Includes a header row and one hline."
  (let ((header (cl-loop for c from 1 to ncols
                         collect (format "col%d" c))))
    (cons header
          (cons 'hline
                (cl-loop for _ from 1 to nrows
                         collect (cl-loop for _ from 1 to ncols
                                          collect (number-to-string
                                                   (fuzz--random-int 1 100))))))))

;;; Fuzz: recalculate on random tables

(ert-deftest test-org-table-loeb/fuzz-recalculate-addition ()
  "Fuzz: recalculate with $1+$2 formula on random tables."
  (dotimes (_ 50)
    (let* ((nrows (fuzz--random-int 1 20))
           (table (fuzz--random-table nrows 3))
           (formulas '(("$3" . "$1+$2")))
           (result (org-table-loeb-recalculate table formulas)))
      ;; Result should have same dimensions
      (should (= (length result) (+ nrows 2)))  ; +header +hline
      ;; Each data row's $3 should equal $1+$2
      (dolist (row (cddr result))  ; skip header and hline
        (when (listp row)
          (let ((a (string-to-number (nth 0 row)))
                (b (string-to-number (nth 1 row)))
                (c (string-to-number (nth 2 row))))
            (should (= c (+ a b)))))))))

(ert-deftest test-org-table-loeb/fuzz-recalculate-preserves-dimensions ()
  "Fuzz: recalculate never changes table dimensions."
  (dotimes (_ 50)
    (let* ((nrows (fuzz--random-int 1 15))
           (ncols (fuzz--random-int 3 6))
           (table (fuzz--random-table nrows ncols))
           ;; Formula on last column: sum of first two (no self-reference)
           (formulas (list (cons (format "$%d" ncols)
                                 (format "$1+$2"))))
           (result (org-table-loeb-recalculate table formulas)))
      ;; Row count preserved
      (should (= (length result) (+ nrows 2)))
      ;; Column count preserved for data rows
      (dolist (row (cddr result))
        (when (listp row)
          (should (= (length row) ncols)))))))

;;; Fuzz: Tarjan SCC on random graphs

(ert-deftest test-org-table-loeb/fuzz-tarjan-dag ()
  "Fuzz: Tarjan on random DAGs finds no non-trivial SCCs."
  (dotimes (_ 100)
    (let* ((n (fuzz--random-int 2 15))
           (nodes (cl-loop for i from 1 to n collect i))
           ;; Build a DAG as an alist: edges only go from lower to higher nodes
           (graph (mapcar (lambda (i)
                            (cons i
                                  (cl-loop for j in nodes
                                           when (and (> j i) (< (random 100) 30))
                                           collect j)))
                          nodes)))
      ;; All SCCs should be singletons (DAG has no cycles)
      (let ((sccs (org-table-loeb--tarjan-scc graph nodes)))
        (dolist (scc sccs)
          (should (= (length scc) 1)))))))

(ert-deftest test-org-table-loeb/fuzz-tarjan-cycle ()
  "Fuzz: Tarjan detects planted cycles."
  (dotimes (_ 50)
    (let* ((cycle-len (fuzz--random-int 2 8))
           (nodes (cl-loop for i from 1 to cycle-len collect i))
           ;; Plant a cycle as an alist: 1->2->3->...->n->1
           (graph (cl-loop for i from 0 below cycle-len
                           collect (cons (nth i nodes)
                                         (list (nth (mod (1+ i) cycle-len)
                                                    nodes))))))
      (let ((sccs (org-table-loeb--tarjan-scc graph nodes)))
        ;; Should find exactly one SCC containing all nodes
        (should (cl-some (lambda (scc) (= (length scc) cycle-len))
                         sccs))))))

;;; Fuzz: cycle detection catches circular formulas

(ert-deftest test-org-table-loeb/fuzz-circular-formulas-detected ()
  "Fuzz: circular formula chains are always detected."
  (dotimes (_ 30)
    (let* ((nrows (fuzz--random-int 2 8))
           (table (fuzz--random-table nrows 2))
           ;; Logical row numbering: row 1 = header, row 2..nrows+1 = data.
           ;; Create a cycle: data row r depends on data row r+1 (wrapping).
           (formulas
            (cl-loop for r from 1 to nrows
                     collect (cons (format "@%d$2" (1+ r))
                                   (format "@%d$2+1"
                                           (+ 2 (mod r nrows)))))))
      (let ((org-table-loeb-allow-cycles nil))
        (should-error
         (org-table-loeb-recalculate table formulas)
         :type 'user-error))
      ;; When cycles are allowed, the sweep of the classic engine
      ;; gives every field a value.
      (let ((org-table-loeb-allow-cycles t))
        (should (= (length (org-table-loeb-recalculate table formulas))
                   (length table)))))))

;;; Differential fuzzing against the classic engine

;; Tables and formulas are generated from a seed with a private
;; generator, so that a seed names the same case on every Emacs.  Run
;; a large sample with scripts/fuzz.sh, and reproduce one case with
;; (fuzz-diff-show SEED).

(defvar fuzz--state 1
  "State of the generator used for differential fuzzing.")

(defun fuzz--next (n)
  "Return the next generated integer in [0, N)."
  (setq fuzz--state
        (logand (+ (* fuzz--state 1103515245) 12345) #x7fffffff))
  (% (ash fuzz--state -8) n))

(defun fuzz--pick (list)
  "Return a generated element of LIST."
  (nth (fuzz--next (length list)) list))

(defun fuzz--chance (percent)
  "Return non-nil in PERCENT cases out of 100."
  (< (fuzz--next 100) percent))

(defconst fuzz--values
  '("1" "2" "3" "10" "0" "-4" "2.5" "" "" "" "abc" "x y" "1:30" "0:45"
    "12:00:30" "nan" "1e3" "[2026-01-05 Mon]" "<2026-02-01 Sun>" "007"
    "3 cm" "-1:15" "a\"b" "1/3" "x" "100" "7")
  "Field contents used by the differential fuzzer.
None contains a reference character: the classic engine does not
terminate when a field reads like a reference to itself.")

(defun fuzz--table (ncols nrows marks)
  "Generate the lines of a table with NCOLS columns and NROWS data lines.
When MARKS is non-nil, the first column holds recalculation marks.
The table never ends with an hline."
  (let ((lines nil)
        (hline (concat "|" (mapconcat (lambda (_) "---")
                                      (number-sequence 1 ncols) "+")
                       "|"))
        (header (fuzz--chance 50)))
    (when (fuzz--chance 10) (push hline lines))
    (dotimes (r nrows)
      (let* ((mark (and marks
                        (fuzz--pick '("" "" "#" "#" "#" "*" "!" "$" "^"
                                      "_" "/"))))
             (fields
              (cl-loop
               for c from 1 to ncols
               collect
               (cond
                ((and marks (= c 1)) mark)
                ((equal mark "!") (format "c%d" c))
                ((equal mark "$") (format "p%d=%s" c (fuzz--pick '("3" "1:30" "x" "2.5"))))
                ((equal mark "^") (format "u%d" c))
                ((equal mark "_") (format "d%d" c))
                ((and header (= r 0) (not marks)) (format "h%d" c))
                (t (fuzz--pick fuzz--values))))))
        (push (concat "| " (mapconcat #'identity fields " | ") " |") lines)
        (when (and (< r (1- nrows))
                   (or (and header (= r 0)) (fuzz--chance 15)))
          (push hline lines))))
    (nreverse lines)))

(defun fuzz--field-ref (ncols nrows marks remote)
  "Generate a reference to a field.
NCOLS, NROWS, MARKS and REMOTE describe the table."
  (let ((c (1+ (fuzz--next ncols)))
        (r (1+ (fuzz--next nrows))))
    (pcase (if (and marks (fuzz--chance 25)) 29
             (fuzz--next (if remote 34 32)))
      ((or 0 1 2 3 4 5) (format "$%d" c))
      (6 "$-1") (7 "$+1") (8 "$0") (9 "$<") (10 "$>") (11 "$>>")
      ((or 12 13 14) (format "@%d$%d" r c))
      (15 (format "@-1$%d" c)) (16 (format "@+1$%d" c))
      (17 "@-1") (18 "@+1")
      (19 (format "@<$%d" c)) (20 (format "@>$%d" c)) (21 "@>")
      (22 (format "@I$%d" c)) (23 (format "@-I$%d" c))
      (24 (format "@II$%d" c)) (25 (format "@I+1$%d" c))
      (26 "@-1$-1") (27 "@#") (28 "$#")
      (29 (if marks (fuzz--pick (list (format "$c%d" c) (format "$p%d" c)
                                      (format "$u%d" c) (format "$d%d" c)))
            (format "@%d" r)))
      (30 (fuzz--pick '("2" "$nosuch" "0.5" "$PROP_x" "B2" "A1" "C&")))
      (31 (format "@%d$%d" (1+ nrows) c))
      (_ (fuzz--pick '("remote(src, @1$1)" "remote(src, @2$2)"
                       "remote(src, @>$>)" "remote(src, @1$3)"
                       "remote(nosuch, @1$1)" "remote($1, @1$1)"
                       "remote(src, B2)" "remote(src, A1)"))))))

(defun fuzz--range-ref (ncols nrows remote)
  "Generate a reference to a range.
NCOLS, NROWS and REMOTE describe the table."
  (let ((c (1+ (fuzz--next ncols)))
        (c2 (1+ (fuzz--next ncols)))
        (r (1+ (fuzz--next nrows)))
        (r2 (1+ (fuzz--next nrows))))
    (pcase (fuzz--next (if remote 20 18))
      ((or 0 1) (format "$%d..$%d" c c2))
      (2 "$-1..$+1") (3 "$<..$>") (4 "$-2..$-1")
      ((or 5 6) (format "@%d$%d..@%d$%d" r c r2 c2))
      (7 (format "@1$%d..@>$%d" c c))
      (8 "@I..@II") (9 (format "@I$%d..@II$%d" c c2)) (10 "@I..II")
      (11 "@2..@-1") (12 (format "@1$%d..@%d" c r)) (13 "@-1$-1..@-1")
      (14 "@<$<..@>$>") (15 "@<..@>>") (16 "@-I..@0")
      (17 (format "@%d..@%d$%d" r r2 c))
      (_ (fuzz--pick '("remote(src, @1$1..@2$2)" "remote(src, @1$1..@>$>)"
                       "remote(src, @I..@II)" "remote(src, A1..B2)"))))))

(defconst fuzz--calc-templates
  '("%r+%r" "%r+%r" "%r*%r-%r" "%r" "%r" "vsum(%g)" "vsum(%g)" "vmean(%g)"
    "vmax(%g)+%r" "vcount(%g)" "%r/%r" "floor((%r+%r)/2)"
    "if(%r > 2, %r, string(\"\"))"
    "if(\"%r\" == \"nan\", string(\"\"), %r+1)"
    "if(\"%g\" == \"[]\", string(\"\"), vsum(%g))"
    "2*%r+x" "sin(%r)" "%r-%r")
  "Calc formula templates; %r is a field reference, %g a range.")

(defconst fuzz--calc-flags
  '("" "" "" "" ";N" ";E" ";EN" ";T" ";t" ";U" ";f2" ";f-1" ";%.2f" ";p20"
    ";n3" ";s2" ";F" ";D" ";E f-1" ";TE" ";u" ";e-2" ";N%d" ";")
  "Mode strings for generated Calc formulas.")

(defconst fuzz--lisp-templates
  '("'(+ %r %r)" "'(concat %r \"-\" %r)" "'(length (list %g))"
    "'(apply #'+ '(%g))" "'(identity %r)" "'(format \"%%s\" '(%g))"
    "'(concat \"%r\" \"%r\")" "'(* 2 %r)" "'(string-to-number %r)"
    "'(list %r)" "'(concat %g)")
  "Lisp formula templates; %r is a field reference, %g a range.")

(defconst fuzz--lisp-flags
  '("" "" ";N" ";N" ";E" ";EN" ";L" ";EL" ";T" ";N%.1f" ";t" ";NL")
  "Mode strings for generated Lisp formulas.")

(defun fuzz--formula (ncols nrows marks remote)
  "Generate the right-hand side of a formula.
NCOLS, NROWS, MARKS and REMOTE describe the table."
  (let* ((lisp (fuzz--chance 30))
         (template (fuzz--pick (if lisp fuzz--lisp-templates
                                 fuzz--calc-templates)))
         (case-fold-search nil))
    (concat
     (replace-regexp-in-string
      "%[rg%]"
      (lambda (m)
        (pcase m
          ("%r" (fuzz--field-ref ncols nrows marks remote))
          ("%g" (fuzz--range-ref ncols nrows remote))
          (_ "%")))
      template t t)
     (fuzz--pick (if lisp fuzz--lisp-flags fuzz--calc-flags)))))

(defun fuzz--target (ncols nrows marks)
  "Generate the left-hand side of a formula.
NCOLS, NROWS and MARKS describe the table."
  (let ((c (1+ (fuzz--next ncols)))
        (c2 (1+ (fuzz--next ncols)))
        (r (1+ (fuzz--next nrows)))
        (r2 (1+ (fuzz--next nrows))))
    (pcase (fuzz--next 30)
      ((or 0 1 2 3 4 5 6 7 8 9 10) (format "$%d" c))
      ((or 11 12 13 14 15 16 17) (format "@%d$%d" r c))
      ((or 18 19) (format "@>$%d" c))
      (20 "$>") (21 "$<") (22 (format "@%d" r)) (23 "@>")
      ((or 24 25) (format "@%d$%d..@%d$%d" (min r r2) (min c c2)
                          (max r r2) (max c c2)))
      (26 (format "@<$%d" c))
      (27 (if marks (fuzz--pick (list (format "$u%d" c) (format "$d%d" c)))
            (format "@%d$>" r)))
      (28 (format "$%d" (1+ ncols)))
      (_ (format "@%d$%d" r (1+ ncols))))))

(defun fuzz--case (seed)
  "Generate the differential test case named by SEED.
Return a plist with the buffer text and the settings to bind."
  (setq fuzz--state (+ 7919 (* 104729 seed)))
  (dotimes (_ 3) (fuzz--next 2))
  (let* ((marks (fuzz--chance 20))
         (ncols (+ (if marks 3 2) (fuzz--next 4)))
         (nrows (+ 2 (fuzz--next 5)))
         (remote (fuzz--chance 30))
         (lines (fuzz--table ncols nrows marks))
         (formulas
          (cl-loop repeat (1+ (fuzz--next 4))
                   collect (concat (fuzz--target ncols nrows marks) "="
                                   (fuzz--formula ncols nrows marks remote)))))
    (list :text (concat
                 (and remote "#+NAME: src\n| 5 | 6 |  |\n|---+---+---|\n\
| 7 | x | 1:15 |\n| 2 |  | 9 |\n\n")
                 (mapconcat #'identity lines "\n")
                 "\n#+TBLFM: " (mapconcat #'identity formulas "::") "\n")
          :standard (fuzz--pick '(from from t nil))
          :create (fuzz--pick '(nil nil t))
          :cross (fuzz--pick '(t t t nil error))
          :iterate (fuzz--chance 25))))

(defun fuzz--depth-error-p (err)
  "Non-nil when ERR reports that Lisp nesting was exhausted."
  (and err
       (or (memq (car err) '(excessive-lisp-nesting recursion-error))
           (string-match-p "nesting exceeds" (error-message-string err)))))

(defun fuzz--outcome (case engine all forward)
  "Recalculate the table of CASE with ENGINE.
ALL is the argument for `org-table-recalculate'.  FORWARD is the
value for `org-table-loeb-resolve-forward-references'.  Return the
list of the buffer text, the error signaled and, when iterating, the
last message.

Symbolic Calc results can double in size with every pass, and so can
dates.  A pass which starts with a table much larger than the
original one, or with a date in a year of six digits, signals an
error instead, with both engines alike, so that iterating such
a table ends.  When Lisp nesting is exhausted, which depends on how
deep the call stack of the engine is, return the symbol `depth'."
  (org-table-loeb-install)
  (with-temp-buffer
    (org-mode)
    (insert (plist-get case :text))
    (goto-char (point-max))
    (re-search-backward "^[ \t]*|")
    (let ((org-table-formula-engine engine)
          (org-table-loeb-resolve-forward-references forward)
          (org-table-formula-create-columns (plist-get case :create))
          (org-table-use-standard-references (plist-get case :standard))
          (org-table-relative-ref-may-cross-hline (plist-get case :cross))
          (inhibit-message t)
          (message-log-max nil)
          (limit (+ 800 (buffer-size)))
          (last nil)
          (failure nil))
      (cl-letf* ((orig (symbol-function 'message))
                 ((symbol-function 'message)
                  (lambda (fmt &rest args)
                    (when fmt (setq last (apply #'format-message fmt args)))
                    (apply orig fmt args)))
                 (guard (lambda (&rest _)
                          (when (or (> (buffer-size) limit)
                                    ;; A date summed with itself: Calc
                                    ;; takes ever longer to format
                                    ;; years with many digits.
                                    (save-excursion
                                      (goto-char (point-min))
                                      (re-search-forward
                                       "[[<][0-9]\\{6,\\}-" nil t)))
                            (error "Fuzz: table exploded")))))
        (advice-add 'org-table-recalculate :before guard)
        (unwind-protect
            (condition-case err
                (org-table-recalculate all)
              (error (setq failure err)))
          (advice-remove 'org-table-recalculate guard)))
      (if (or (fuzz--depth-error-p failure)
              (string-match-p "nesting exceeds" (buffer-string)))
          'depth
        (list (buffer-substring-no-properties (point-min) (point-max))
              failure
              ;; The final message of a successful iteration.  After
              ;; an error the last message is whatever some library
              ;; happened to say, once per session.
              (and (eq all 'iterate) (not failure) last))))))

(defun fuzz--cycles (case &optional text)
  "Return the circular references of the table of CASE.
When TEXT is non-nil, look at the table in TEXT instead, with the
settings of CASE."
  (with-temp-buffer
    (org-mode)
    (insert (or text (plist-get case :text)))
    (goto-char (point-max))
    (re-search-backward "^[ \t]*|")
    (let ((org-table-relative-ref-may-cross-hline (plist-get case :cross)))
      (condition-case nil
          (org-table-loeb-cycles)
        (error 'error)))))

(defun fuzz--bars (text)
  "Return the number of vertical bars in the last table of TEXT."
  (let ((table (car (last (split-string
                           (car (split-string text "#\\+TBLFM:"))
                           "\n\n" t)))))
    (cl-count ?| table)))

(defun fuzz-diff-check (seed)
  "Run the differential test case SEED.
Return nil when the engines agree, the symbol `depth' when a formula
exhausted Lisp nesting, or a list describing the divergence.  Four
properties are checked:

1. With forward-reference resolution off, one recalculation gives
   the same buffer and the same error with both engines.
2. In the same setting, iterating gives the same buffer, error and
   final message (checked for a quarter of the cases).
3. With forward-reference resolution on, if the formulas have no
   circular reference and no engine signals an error, one loeb
   recalculation gives the table the classic engine converges to,
   unless the formulas add columns or change recalculation marks.
4. In the same case, iterating with the loeb engine converges to
   the table the classic engine converges to."
  (catch 'depth
    (let* ((case (fuzz--case seed))
           (run (lambda (engine all forward)
                  (let ((outcome (fuzz--outcome case engine all forward)))
                    (when (eq outcome 'depth) (throw 'depth 'depth))
                    outcome)))
           (classic (funcall run 'classic 'all nil))
           (loeb (funcall run 'loeb 'all nil))
           (problems nil))
      (unless (equal classic loeb)
        (push (list :single-pass :classic classic :loeb loeb) problems))
      (when (plist-get case :iterate)
        (let ((c (funcall run 'classic 'iterate nil))
              (l (funcall run 'loeb 'iterate nil)))
          (unless (equal c l)
            (push (list :iterate :classic c :loeb l) problems))))
      (let ((forward (funcall run 'loeb 'all t)))
        (unless (or (nth 1 forward) (fuzz--cycles case)
                    ;; Formulas which add columns can close a cycle
                    ;; which the original table does not have.
                    (fuzz--cycles case (car forward))
                    ;; A formula overwriting the marks of a table
                    ;; changes which lines the next pass computes.
                    (string-match-p "^| [#*!$^_/] |"
                                    (plist-get case :text)))
          (let ((fixed (funcall run 'classic 'iterate nil)))
            ;; A formula which creates a column changes what "$>"
            ;; means for the next pass: the first pass leaves values
            ;; behind in a column which no formula computes anymore,
            ;; so the table reached depends on the first pass.
            (unless (or (nth 1 fixed)
                        (/= (fuzz--bars (plist-get case :text))
                            (fuzz--bars (car forward))))
              (unless (equal (car fixed) (car forward))
                (push (list :fixed-point :classic fixed :loeb forward)
                      problems))
              ;; Iterating reaches the same table.
              (let ((iterated (funcall run 'loeb 'iterate t)))
                (unless (equal (car fixed) (car iterated))
                  (push (list :iterate-forward
                              :classic fixed :loeb iterated)
                        problems)))))))
      (and problems (list :seed seed :case case :problems problems)))))

(defun fuzz-diff-show (seed)
  "Print the differential test case SEED and what both engines make of it."
  (let ((case (fuzz--case seed)))
    (princ (format "seed %d %S\n%s" seed (cddr case) (plist-get case :text)))
    (dolist (problem (let ((result (fuzz-diff-check seed)))
                       (and (consp result) (plist-get result :problems))))
      (princ (format "-- %s\nclassic: %s\n%S\nloeb:    %s\n%S\n"
                     (car problem)
                     (car (plist-get (cdr problem) :classic))
                     (cdr (plist-get (cdr problem) :classic))
                     (car (plist-get (cdr problem) :loeb))
                     (cdr (plist-get (cdr problem) :loeb)))))))

(defun fuzz-diff-batch ()
  "Run the seeds given on the command line as FIRST and COUNT.
Print each seed to standard error before running it, so that a seed
which does not terminate can be identified, and each diverging seed
to standard output."
  (let* ((first (string-to-number (pop command-line-args-left)))
         (count (string-to-number (pop command-line-args-left)))
         (bad 0)
         (deep 0))
    (dotimes (i count)
      (let ((seed (+ first i)))
        (princ (format "seed %d\n" seed) #'external-debugging-output)
        (pcase (fuzz-diff-check seed)
          ('nil nil)
          ('depth (cl-incf deep) (princ (format "DEPTH %d\n" seed)))
          (_ (cl-incf bad) (princ (format "DIVERGE %d\n" seed))))))
    (princ (format "checked %d seeds from %d: %d divergences, \
%d skipped for exhausted Lisp nesting\n"
                   count first bad deep))
    (kill-emacs (if (zerop bad) 0 1))))

(ert-deftest test-org-table-loeb/fuzz-differential ()
  "Both engines agree on generated tables and formulas."
  (let ((diverging (cl-loop for seed from 1 to 400
                            when (consp (fuzz-diff-check seed))
                            collect seed)))
    (should (equal diverging nil))))

(ert-deftest test-org-table-loeb/fuzz-generator-coverage ()
  "The generator produces every kind of construct it is meant to."
  (let ((text (mapconcat (lambda (seed) (plist-get (fuzz--case seed) :text))
                         (number-sequence 1 3000) "")))
    (dolist (re '("remote(" "@I" "@-I" "\\$<" "@>" "\\$-1" "@-1" "'(" ";N"
                  ";E" ";L" ";T" ";t" ";U" "f-1" "%\\.2f" "vsum(" "\\.\\."
                  "| # |" "| \\^ |" "| ! |" "| \\$ |" "|---" "\\$c[0-9]"
                  "@[0-9]+\\$[0-9]+\\.\\.@" "@#" "\\$#" "^| h1 "
                  "[^(]B2" "remote(src, B2)" "remote(src, A1\\.\\.B2)"
                  "\\$p[0-9]" "\\$u[0-9]" "floor(" ";U" "\\$>"))
      (should (string-match-p re text)))))

(provide 'test-org-table-loeb-fuzz)
;;; test-org-table-loeb-fuzz.el ends here
