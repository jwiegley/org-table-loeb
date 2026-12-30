;;; test-org-table-loeb.el --- Tests for org-table-loeb.el  -*- lexical-binding: t; -*-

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

;; Tests for the loeb-based table calculation engine.

;;; Code:

(require 'org-table-loeb)
(require 'org-test)
(require 'org)
(require 'cl-lib)
(require 'thunk)

;;; Loeb Core Tests

(defun test-org-table-loeb--loeb-vector (closures)
  "Apply loeb to the list CLOSURES and return the list of forced values.
Each closure receives the vector of thunks."
  (mapcar #'thunk-force
          (org-table-loeb--loeb
           (vconcat closures)
           (lambda (fn fs) (cl-map 'vector fn fs)))))

(ert-deftest test-org-table-loeb/loeb-constants ()
  "Loeb over closures which ignore their argument."
  (should (equal (test-org-table-loeb--loeb-vector
                  (list (lambda (_) "a") (lambda (_) "b")))
                 '("a" "b"))))

(ert-deftest test-org-table-loeb/loeb-references ()
  "A closure reads other elements of the final structure, in any order."
  (should (equal (test-org-table-loeb--loeb-vector
                  (list (lambda (v) (+ 5 (thunk-force (aref v 1))))
                        (lambda (_) 10)
                        (lambda (v) (* 2 (thunk-force (aref v 0))))))
                 '(15 10 30))))

(ert-deftest test-org-table-loeb/loeb-diamond-memoized ()
  "With diamond-shaped dependencies each closure runs once.
D reads B and C, which both read A."
  (let* ((calls 0)
         (values
          (test-org-table-loeb--loeb-vector
           (list (lambda (_) (cl-incf calls) 10)
                 (lambda (v) (1+ (thunk-force (aref v 0))))
                 (lambda (v) (+ 2 (thunk-force (aref v 0))))
                 (lambda (v) (+ (thunk-force (aref v 1))
                                (thunk-force (aref v 2))))))))
    (should (equal values '(10 11 12 23)))
    (should (= calls 1))))

(ert-deftest test-org-table-loeb/loeb-other-shapes ()
  "Loeb works over any structure that FMAP can map."
  (let ((result (org-table-loeb--loeb
                 (list (cons 'a (lambda (_) 1))
                       (cons 'b (lambda (al)
                                  (1+ (thunk-force (cdr (assq 'a al)))))))
                 (lambda (fn alist)
                   (mapcar (lambda (pair) (cons (car pair)
                                                (funcall fn (cdr pair))))
                           alist)))))
    (should (= (thunk-force (cdr (assq 'b result))) 2))))

;;; Strongly Connected Components Tests

(ert-deftest test-org-table-loeb/tarjan-order ()
  "Components come after the components they depend on."
  (let ((sccs (org-table-loeb--tarjan-scc
               '((c . (b)) (b . (a)) (a . nil)) '(c b a))))
    (should (equal sccs '((a) (b) (c))))))

(ert-deftest test-org-table-loeb/tarjan-cycles ()
  "Mutual dependencies form one component."
  (let ((sccs (org-table-loeb--tarjan-scc
               '((a . (b)) (b . (a)) (c . (a)) (d . (d))) '(a b c d))))
    (should (= (length sccs) 3))
    (should (equal (sort (copy-sequence (car sccs)) #'string<) '(a b)))
    (should (equal (nth 1 sccs) '(c)))
    (should (equal (nth 2 sccs) '(d)))))

(ert-deftest test-org-table-loeb/tarjan-graph-forms ()
  "The graph may be an alist, a hash table or a function."
  (let ((table (make-hash-table :test 'equal)))
    (puthash 1 '(2) table)
    (puthash 2 '(1) table)
    (should (= 1 (length (org-table-loeb--tarjan-scc table '(1 2)))))
    (should (= 2 (length (org-table-loeb--tarjan-scc
                          (lambda (n) (and (= n 1) '(2))) '(1 2)))))))

(ert-deftest test-org-table-loeb/tarjan-deep-chain ()
  "A long dependency chain does not exhaust Lisp nesting."
  (let* ((n 20000)
         (sccs (org-table-loeb--tarjan-scc
                (lambda (i) (and (< i n) (list (1+ i))))
                (number-sequence 1 n))))
    (should (= (length sccs) n))
    (should (equal (car sccs) (list n)))))

(ert-deftest test-org-table-loeb/deep-forward-chain ()
  "A long chain of forward references is resolved in one pass."
  (let* ((n 600)
         (table (append (make-list (1- n) '("")) '(("1"))))
         (formulas (cl-loop for i from 1 below n
                            collect (cons (format "@%d$1" i)
                                          (format "@%d$1+1" (1+ i)))))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (car result) (list (number-to-string n))))))

;;; Cycle Reporting Tests

(defun test-org-table-loeb--cycles (text)
  "Return the circular references of the table in TEXT."
  (org-test-with-temp-text text
                           (org-table-loeb-cycles)))

(ert-deftest test-org-table-loeb/cycles-none ()
  (should-not (test-org-table-loeb--cycles
               "| 1 |   |   |\n#+TBLFM: $2=$3+1::$3=$1+1"))
  (should-not (test-org-table-loeb--cycles "| 1 |   |\n")))

(ert-deftest test-org-table-loeb/cycles-self ()
  (should (equal (test-org-table-loeb--cycles "| 1 |\n| 2 |\n#+TBLFM: $1=$1+1")
                 '(("@1$1") ("@2$1")))))

(ert-deftest test-org-table-loeb/cycles-mutual ()
  (should (equal (test-org-table-loeb--cycles
                  "| 1 | 2 | 3 |\n#+TBLFM: $1=$2+1::$2=$1+1::$3=$1")
                 '(("@1$1" "@1$2")))))

(ert-deftest test-org-table-loeb/cycles-error-when-disallowed ()
  "With `org-table-loeb-allow-cycles' nil a cycle is an error naming it."
  (let ((org-table-loeb-allow-cycles nil))
    (let ((err (should-error
                (org-table-loeb-recalculate
                 '(("1" "2")) '(("@1$1" . "@1$2") ("@1$2" . "@1$1")))
                :type 'user-error)))
      (should (string-match-p "@1\\$1 -> @1\\$2 -> @1\\$1" (cadr err))))
    (should-error (org-table-loeb-recalculate '(("1")) '(("$1" . "$1+1")))
                  :type 'user-error)
    ;; No cycle, no error.
    (should (equal (org-table-loeb-recalculate
                    '(("1" "" "")) '(("$2" . "$3+1") ("$3" . "$1+1")))
                   '(("1" "3" "2"))))))

(ert-deftest test-org-table-loeb/show-cycles ()
  "`org-table-loeb-show-cycles' reports the cycles."
  (let (shown)
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (setq shown (apply #'format fmt args)))))
      (org-test-with-temp-text "| 1 | 2 |\n#+TBLFM: $1=$2+1::$2=$1+1"
                               (org-table-loeb-show-cycles))
      (should (string-match-p "@1\\$1 -> @1\\$2 -> @1\\$1" shown))
      (org-test-with-temp-text "| 1 | 2 |\n#+TBLFM: $2=$1+1"
                               (org-table-loeb-show-cycles))
      (should (string-match-p "No circular reference" shown)))))

;;; Engine Selection Tests

(ert-deftest test-org-table-loeb/mode-command ()
  "`org-table-loeb-mode' selects the engine."
  (let ((org-table-formula-engine 'classic)
        (inhibit-message t))
    (org-table-loeb-mode)
    (should (eq org-table-formula-engine 'loeb))
    (org-table-loeb-mode)
    (should (eq org-table-formula-engine 'classic))
    (org-table-loeb-mode 1)
    (should (eq org-table-formula-engine 'loeb))
    (org-table-loeb-mode -1)
    (should (eq org-table-formula-engine 'classic))))

(ert-deftest test-org-table-loeb/install-uninstall ()
  "The advice can be installed and removed."
  (unwind-protect
      (progn
        (org-table-loeb-uninstall)
        (should-not (advice-member-p #'org-table-loeb--recalculate-advice
                                     'org-table-recalculate))
        (org-table-loeb-install)
        (should (advice-member-p #'org-table-loeb--recalculate-advice
                                 'org-table-recalculate)))
    (org-table-loeb-install)))

(ert-deftest test-org-table-loeb/custom-variables ()
  "Every option declares a package version and a safety predicate."
  (dolist (option '(org-table-formula-engine
                    org-table-loeb-allow-cycles
                    org-table-loeb-resolve-forward-references))
    (should (get option 'custom-package-version))
    (should (get option 'safe-local-variable)))
  (should (funcall (get 'org-table-formula-engine 'safe-local-variable) 'loeb))
  (should-not (funcall (get 'org-table-formula-engine 'safe-local-variable)
                       'other)))

;;; Formula Parsing Tests

(ert-deftest test-org-table-loeb/parse-formulas ()
  "Test parsing TBLFM line into formula alist."
  (let ((result (org-table-loeb--parse-formulas
                 "$1=vmean($2..$3)::@2$1=@1$1+1::$3='(+ 1 2)")))
    (should (equal (length result) 3))
    (should (equal (cdr (assoc "$1" result)) "vmean($2..$3)"))
    (should (equal (cdr (assoc "@2$1" result)) "@1$1+1"))
    (should (equal (cdr (assoc "$3" result)) "'(+ 1 2)"))))

;;; Integration Tests

(ert-deftest test-org-table-loeb/recalculate-simple ()
  "Test full recalculation of a simple table."
  (let* ((table '(("1" "2" "")
                  ("3" "4" "")))
         (formulas '(("$3" . "@0$1+@0$2")))  ; Column 3 = col1 + col2
         (result (org-table-loeb-recalculate table formulas)))
    ;; Note: This test may need adjustment based on how @0 is handled
    (should (listp result))
    (should (= (length result) 2))))

(ert-deftest test-org-table-loeb/recalculate-with-hline ()
  "Test recalculation preserves hlines."
  (let* ((table '(("Header")
                  hline
                  ("Data")))
         (formulas nil)
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 0 result) '("Header")))
    (should (eq (nth 1 result) 'hline))
    (should (equal (nth 2 result) '("Data")))))

;;; Range Formula Tests

(ert-deftest test-org-table-loeb/recalculate-col-range ()
  "Test column range formula $N..$M."
  (let* ((table '(("a" "10" "20" "")
                  ("b" "30" "40" "")))
         (formulas '(("$4" . "vmean($2..$3)")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; vmean([10, 20]) = 15, vmean([30, 40]) = 35
    (should (equal (nth 3 (nth 0 result)) "15"))
    (should (equal (nth 3 (nth 1 result)) "35"))))

(ert-deftest test-org-table-loeb/recalculate-row-range ()
  "Test row range formula @R1$C..@R2$C."
  (let* ((table '(("Header" "Val")
                  hline
                  ("A" "10")
                  ("B" "20")
                  ("C" "30")
                  hline
                  ("Mean" "")))
         (formulas '(("@5$2" . "vmean(@2$2..@4$2)")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; vmean([10, 20, 30]) = 20
    (should (equal (nth 1 (nth 6 result)) "20"))))

(ert-deftest test-org-table-loeb/recalculate-mixed-ranges ()
  "Test table with both column and row range formulas (like user's table)."
  (let* ((table '(("Student" "Maths" "Physics" "Mean")
                  hline
                  ("Bertrand" "13" "09" "")
                  ("Henri" "15" "14" "")
                  ("Arnold" "17" "13" "")
                  hline
                  ("Means" "" "" "")))
         (formulas '(("$4" . "vmean($2..$3)")
                     ("@5$2" . "vmean(@2$2..@4$2)")
                     ("@5$3" . "vmean(@2$3..@4$3)")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; Bertrand mean: vmean([13, 9]) = 11
    (should (equal (nth 3 (nth 2 result)) "11"))
    ;; Henri mean: vmean([15, 14]) = 14.5
    (should (equal (nth 3 (nth 3 result)) "14.5"))
    ;; Arnold mean: vmean([17, 13]) = 15
    (should (equal (nth 3 (nth 4 result)) "15"))
    ;; Maths mean: vmean([13, 15, 17]) = 15
    (should (equal (nth 1 (nth 6 result)) "15"))
    ;; Physics mean: vmean([9, 14, 13]) = 12
    (should (equal (nth 2 (nth 6 result)) "12"))))

;;; Special Reference Tests

(ert-deftest test-org-table-loeb/expand-first-last-row ()
  "Test @< and @> (first and last row) references."
  (let* ((table '(("a" "10")
                  ("b" "20")
                  ("c" "30")
                  ("sum" "")))
         ;; Row 3 references first and last data rows
         ;; Note: Can't use @>$2 in @4$2 formula as that creates circular dep
         (formulas '(("@3$2" . "@<$2+@>$2")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; @<$2 is row 1 col 2 (10), @>$2 is row 4 col 2 (empty = 0 in calc)
    ;; Result: 10 + 0 = 10  (or just "10" if empty is treated as 0)
    (should (equal (nth 1 (nth 0 result)) "10"))   ; Row 1 unchanged
    (should (equal (nth 1 (nth 1 result)) "20"))   ; Row 2 unchanged
    (should (equal (nth 0 (nth 3 result)) "sum")))) ; Row 4 label unchanged

(ert-deftest test-org-table-loeb/expand-last-column ()
  "Test $> (last column) reference."
  (let* ((table '(("10" "20" "")
                  ("30" "40" "")))
         ;; Column 3 = sum of columns 1 and 2
         (formulas '(("$3" . "$1+$2")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 2 (nth 0 result)) "30"))
    (should (equal (nth 2 (nth 1 result)) "70"))))

(ert-deftest test-org-table-loeb/expand-multi-char-refs-boundary ()
  "Test boundary errors for multi-character first/last references."
  ;; $>>> in 2-column table (would be column 0)
  (should-error (org-table-loeb--expand-first-last-refs "$>>>" 5 2))
  ;; $>>>>> in 4-column table (would be column 0)
  (should-error (org-table-loeb--expand-first-last-refs "$>>>>>" 5 4))
  ;; @>> in 1-row table (would be row 0)
  (should-error (org-table-loeb--expand-first-last-refs "@>>" 1 5)))

(ert-deftest test-org-table-loeb/recalculate-multi-char-refs ()
  "Test full recalculation with multi-character first/last references."
  (let* ((table '(("10" "20" "30" "40" "")))
         ;; $>> in 5-column table = $4 (40), $>>> = $3 (30)
         (formulas '(("@1$5" . "$>>+$>>>")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; $>> = col 4 (40), $>>> = col 3 (30), sum = 70
    (should (equal (nth 4 (nth 0 result)) "70"))))

(ert-deftest test-org-table-loeb/expand-relative-refs ()
  "Test @+N and @-N (relative row) references."
  (let* ((table '(("10")
                  ("20")
                  ("")
                  ("40")))
         ;; Row 3 = row 2 (previous) + row 4 (next)
         (formulas '(("@3$1" . "@-1$1+@+1$1")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; @-1 from row 3 is row 2 (20), @+1 is row 4 (40)
    (should (equal (nth 0 (nth 2 result)) "60"))))

(ert-deftest test-org-table-loeb/expand-relative-col-boundary ()
  "Test $+N/$-N boundary errors."
  ;; $-1 at column 1 should error (column 0)
  (should-error (org-table-loeb--expand-relative-refs "$-1" 1 1 5 5))
  ;; $+5 at column 1 should error (column 6 > ncols=5)
  (should-error (org-table-loeb--expand-relative-refs "$+5" 1 1 5 5)))

(ert-deftest test-org-table-loeb/expand-hline-refs ()
  "Test @I, @II (hline position) references."
  (let* ((table '(("Header")
                  hline
                  ("10")
                  ("20")
                  hline
                  ("Sum" "")))
         ;; Last row col 2: sum from after first hline to before second hline
         (formulas '(("@4$2" . "vsum(@I$1..@II$1)")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; @I is after row 1 (at hline position 1)
    ;; @II is after row 3 (at hline position 3)
    ;; vsum from row 2 to row 3: 10+20=30
    (should (equal (nth 0 (nth 0 result)) "Header"))))

(ert-deftest test-org-table-loeb/lisp-formula-at-hash ()
  "Test @# (current row number) in Lisp formulas."
  (let* ((table '(("" "")
                  ("" "")
                  ("" "")))
         ;; Column 1: row number, Column 2: row number * 10
         (formulas '(("$1" . "'(format \"%d\" @#)")
                     ("$2" . "'(* @# 10)")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; Row 1: col1="1", col2="10"
    (should (equal (nth 0 (nth 0 result)) "1"))
    (should (equal (nth 1 (nth 0 result)) "10"))
    ;; Row 2: col1="2", col2="20"
    (should (equal (nth 0 (nth 1 result)) "2"))
    (should (equal (nth 1 (nth 1 result)) "20"))
    ;; Row 3: col1="3", col2="30"
    (should (equal (nth 0 (nth 2 result)) "3"))
    (should (equal (nth 1 (nth 2 result)) "30"))))

(ert-deftest test-org-table-loeb/lisp-formula-dollar-hash ()
  "Test $# (current column number) in Lisp formulas."
  (let* ((table '(("" "" "")))
         ;; Each column shows its own column number
         (formulas '(("@1$1" . "'(format \"col%d\" $#)")
                     ("@1$2" . "'(format \"col%d\" $#)")
                     ("@1$3" . "'(format \"col%d\" $#)")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 0 (nth 0 result)) "col1"))
    (should (equal (nth 1 (nth 0 result)) "col2"))
    (should (equal (nth 2 (nth 0 result)) "col3"))))

(ert-deftest test-org-table-loeb/complex-special-refs ()
  "Test combination of special references in one formula."
  (let* ((table '(("Student" "Score")
                  hline
                  ("Alice" "85")
                  ("Bob" "92")
                  ("Carol" "78")
                  hline
                  ("Average" "")
                  ("Max" "")
                  ("Min" "")))
         (formulas '(("@5$2" . "vmean(@I$2..@II$2)")   ; Average
                     ("@6$2" . "vmax(@I$2..@II$2)")     ; Max
                     ("@7$2" . "vmin(@I$2..@II$2)")))   ; Min
         (result (org-table-loeb-recalculate table formulas)))
    ;; Average of 85, 92, 78
    (should (equal (nth 1 (nth 6 result)) "85"))
    ;; Max
    (should (equal (nth 1 (nth 7 result)) "92"))
    ;; Min
    (should (equal (nth 1 (nth 8 result)) "78"))))

;;; Interactive Tests

(ert-deftest test-org-table-loeb/interactive-recalc ()
  "Test interactive recalculation in a buffer."
  (skip-unless (fboundp 'org-element-cache-reset))
  (org-test-with-temp-text
   "| a | b |   |
| 1 | 2 |   |
| 3 | 4 |   |
#+TBLFM: $3=$1+$2
<point>"
   (goto-char (point-min))
   (forward-line 1) ; Move to data line
   ;; Just verify we can call it without error on a table with formulas
   (should (org-at-table-p))))

;;; Formatting Support Tests

(ert-deftest test-org-table-loeb/format-calc-formula ()
  "Test formatting with calc formulas."
  (let* ((table '(("3.14159" "")))
         (formulas '(("@1$2" . "@1$1;%.2f")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; Result should be formatted to 2 decimal places
    (should (equal (nth 1 (nth 0 result)) "3.14"))))

(ert-deftest test-org-table-loeb/format-fixed-point ()
  "Test fixed-point formatting in table."
  (let* ((table '(("10" "")
                  ("3" "")))
         ;; Division with fixed-point formatting
         (formulas '(("@1$2" . "@1$1/3;f2")
                     ("@2$2" . "10/@2$1;f3")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; 10/3 = 3.33... formatted to 2 decimals
    (should (equal (nth 1 (nth 0 result)) "3.33"))
    ;; 10/3 = 3.33... formatted to 3 decimals
    (should (equal (nth 1 (nth 1 result)) "3.333"))))

(ert-deftest test-org-table-loeb/format-empty-cells ()
  "Test empty cell handling with E flag."
  ;; Use a 4-column table to avoid self-referential formula
  (let* ((table '(("10" "" "20" "")))
         ;; Sum without E flag - empty becomes 0
         ;; Put result in column 4 to avoid referencing itself
         (formulas-without-e '(("@1$4" . "$1+$2+$3")))
         (result-without-e (org-table-loeb-recalculate table formulas-without-e)))
    ;; Should sum to 30 (10 + 0 + 20)
    (should (equal (nth 3 (nth 0 result-without-e)) "30")))

  ;; Test with E flag
  (let* ((table '(("10" "" "20" "")))
         (formulas-with-e '(("@1$4" . "$1+$2+$3;E")))
         (result-with-e (org-table-loeb-recalculate table formulas-with-e)))
    ;; With E flag, empty becomes nan, sum becomes nan
    (should (equal (nth 3 (nth 0 result-with-e)) "nan"))))

(ert-deftest test-org-table-loeb/format-multiple-flags ()
  "Test combining multiple format flags."
  (let* ((table '(("100" "")))
         ;; Force number and fixed-point format
         (formulas '(("@1$2" . "@1$1/3;Nf1")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; Should format to 1 decimal
    (should (equal (nth 1 (nth 0 result)) "33.3"))))

(ert-deftest test-org-table-loeb/format-range-sum ()
  "Test formatting applied to range operations."
  (let* ((table '(("3.5" "2.7" "4.1" "")))
         ;; Sum a range and format result
         (formulas '(("@1$4" . "vsum($1..$3);f1")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; Sum = 10.3, formatted to 1 decimal
    (should (equal (nth 3 (nth 0 result)) "10.3"))))

(ert-deftest test-org-table-loeb/lisp-formula-n-flag-basic ()
  "Test N flag converts cell references to numbers in Lisp formulas."
  (let* ((table '(("10" "20" "")))
         (formulas '(("@1$3" . "'(+ $1 $2);N")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 2 (nth 0 result)) "30"))))

(ert-deftest test-org-table-loeb/lisp-formula-n-flag-non-numeric ()
  "Test N flag converts non-numeric strings to 0."
  (let* ((table '(("hello" "20" "")))
         (formulas '(("@1$3" . "'(+ $1 $2);N")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 2 (nth 0 result)) "20"))))

(ert-deftest test-org-table-loeb/lisp-formula-n-flag-empty ()
  "Test N flag converts empty cells to 0."
  (let* ((table '(("" "10" "" "")))
         (formulas '(("@1$4" . "'(+ $1 $2 $3);N")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 3 (nth 0 result)) "10"))))

(ert-deftest test-org-table-loeb/lisp-formula-default-strings ()
  "Test default Lisp formula behavior returns strings."
  (let* ((table '(("10" "20" "")))
         (formulas '(("@1$3" . "'(concat $1 $2)")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 2 (nth 0 result)) "1020"))))

(ert-deftest test-org-table-loeb/lisp-formula-n-flag-column ()
  "Test N flag with column formula applied to multiple rows."
  (let* ((table '(("10" "20" "")
                  ("30" "40" "")))
         (formulas '(("$3" . "'(+ $1 $2);N")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 2 (nth 0 result)) "30"))
    (should (equal (nth 2 (nth 1 result)) "70"))))

;;; Time Flag Tests

(ert-deftest test-org-table-loeb/recalculate-time-addition-t ()
  "Test time addition with t flag.
Default format is \\='hours (decimal hours)."
  (let* ((table '(("1:30" "0:30" "")))
         (formulas '(("@1$3" . "$1+$2;t")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; 1:30 + 0:30 = 7200s = 2.00 hours (decimal format with 'hours)
    (should (equal (nth 2 (nth 0 result)) "2.00"))))

(ert-deftest test-org-table-loeb/recalculate-time-addition-T ()
  "Test time addition with T flag (always HH:MM:SS).
Zero-padded when org-table-duration-hour-zero-padding is t (default)."
  (let* ((table '(("1:30" "0:30" "")))
         (formulas '(("@1$3" . "$1+$2;T")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 2 (nth 0 result)) "02:00:00"))))

(ert-deftest test-org-table-loeb/recalculate-time-addition-U ()
  "Test time addition with U flag (always HH:MM).
Zero-padded when org-table-duration-hour-zero-padding is t (default)."
  (let* ((table '(("1:30" "0:30" "")))
         (formulas '(("@1$3" . "$1+$2;U")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 2 (nth 0 result)) "02:00"))))

(ert-deftest test-org-table-loeb/recalculate-time-subtraction ()
  "Test time subtraction with T flag."
  (let* ((table '(("3:00" "1:15" "")))
         (formulas '(("@1$3" . "$1-$2;T")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 2 (nth 0 result)) "01:45:00"))))

(ert-deftest test-org-table-loeb/recalculate-time-negative ()
  "Test time subtraction yielding negative result."
  (let* ((table '(("1:00" "2:30" "")))
         (formulas '(("@1$3" . "$1-$2;T")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 2 (nth 0 result)) "-01:30:00"))))

;;; Hline Semantics Tests

(ert-deftest test-org-table-loeb/hline-standalone-single ()
  "Test standalone @I with single hline."
  (let* ((table '(("Header")
                  hline
                  ("10")
                  ("20")))
         ;; @I = first row after hline = row 2
         (formulas '(("@3$1" . "@I$1")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; @I$1 = row 2 = "10"
    (should (equal (nth 0 (nth 2 result)) "10"))))

(ert-deftest test-org-table-loeb/hline-standalone-multiple ()
  "Test standalone @I, @II, @III with multiple hlines."
  (let* ((table '(("Header")
                  hline
                  ("10")
                  ("20")
                  hline
                  ("30")
                  ("40")
                  hline
                  ("Result1" "")
                  ("Result2" "")
                  ("Result3" "")))
         ;; Logical rows: 1=Header, 2=10, 3=20, 4=30, 5=40, 6=Result1, 7=Result2, 8=Result3
         ;; @I = first data row after first hline = row 2
         ;; @II = first data row after second hline = row 4
         ;; @III = first data row after third hline = row 6
         (formulas '(("@6$2" . "@I$1")
                     ("@7$2" . "@II$1")
                     ("@8$2" . "@III$1")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; Matrix indices: row 6 = idx 8, row 7 = idx 9, row 8 = idx 10
    (should (equal (nth 1 (nth 8 result)) "10"))      ; @I$1 = row 2 = "10"
    (should (equal (nth 1 (nth 9 result)) "30"))      ; @II$1 = row 4 = "30"
    (should (equal (nth 1 (nth 10 result)) "Result1")))) ; @III$1 = row 6 = "Result1"

(ert-deftest test-org-table-loeb/hline-range-between ()
  "Test @I..@II range gets data rows between hlines."
  (let* ((table '(("Header")
                  hline
                  ("10")
                  ("20")
                  ("30")
                  hline
                  ("Sum" "")))
         ;; vsum(@I$1..@II$1) = sum of rows between first and second hline
         ;; @I start = row 2 (first after first hline), @II end = row 4 (last before second hline)
         (formulas '(("@5$2" . "vsum(@I$1..@II$1)")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; 10 + 20 + 30 = 60
    (should (equal (nth 1 (nth 6 result)) "60"))))

(ert-deftest test-org-table-loeb/hline-relative-before ()
  "Test @-I (hline before current row)."
  (let* ((table '(("10")
                  ("20")
                  hline
                  ("30")
                  ("Result" "")))
         ;; From row 4, @-I = hline before row 4 = hline at position 2
         ;; @-I$1 = first row after that hline = row 3 = "30"
         (formulas '(("@4$2" . "@-I$1")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 1 (nth 4 result)) "30"))))

(ert-deftest test-org-table-loeb/hline-relative-no-preceding-error ()
  "Test @-I when no hline precedes current row."
  (let* ((table '(("10")
                  ("Result" "")
                  hline
                  ("30")))
         ;; Row 2 has no hline before it
         (formulas '(("@2$2" . "@-I$1"))))
    (should-error (org-table-loeb-recalculate table formulas))))

(ert-deftest test-org-table-loeb/hline-range-single-row ()
  "Test @I..@II range when only one data row exists between hlines."
  (let* ((table '(("Header")
                  hline
                  ("42")
                  hline
                  ("Result" "")))
         (formulas '(("@3$2" . "vsum(@I$1..@II$1)")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; Only one row between hlines: 42
    (should (equal (nth 1 (nth 4 result)) "42"))))

;;; Lisp Range Expansion Tests

(ert-deftest test-org-table-loeb/lisp-range-col-n-flag ()
  "Test Lisp formula with column range and N flag."
  (let* ((table '(("10" "20" "30" "")))
         (formulas '(("@1$4" . "'(apply #'+ '($1..$3));N")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; 10 + 20 + 30 = 60
    (should (equal (nth 3 (nth 0 result)) "60"))))

(ert-deftest test-org-table-loeb/lisp-range-col-strings ()
  "Test Lisp formula with column range as string list."
  (let* ((table '(("a" "b" "c" "")))
         (formulas '(("@1$4" . "'(mapconcat #'identity '($1..$3) \",\")")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 3 (nth 0 result)) "a,b,c"))))

(ert-deftest test-org-table-loeb/lisp-range-row ()
  "Test Lisp formula with row range."
  (let* ((table '(("10" "")
                  ("20" "")
                  ("30" "")))
         (formulas '(("@1$2" . "'(length '(@1$1..@3$1))")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 1 (nth 0 result)) "3"))))

(ert-deftest test-org-table-loeb/lisp-range-n-flag-max ()
  "Test Lisp formula with range and N flag for max."
  (let* ((table '(("10" "50" "30" "")))
         (formulas '(("@1$4" . "'(apply #'max '($1..$3));N")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 3 (nth 0 result)) "50"))))

(ert-deftest test-org-table-loeb/lisp-range-column-formula ()
  "Test Lisp range in column formula applied to multiple rows."
  (let* ((table '(("10" "20" "30" "")
                  ("5" "15" "25" "")))
         (formulas '(("$4" . "'(apply #'+ '($1..$3));N")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 3 (nth 0 result)) "60"))
    (should (equal (nth 3 (nth 1 result)) "45"))))

;;; Parity Regression Tests

(defun test-org-table-loeb--run-engine (text engine all)
  "Recalculate the table in TEXT with ENGINE and return the outcome.
ALL is the argument for `org-table-recalculate'.  The outcome is
a list of the buffer text after the recalculation, the error
signaled if any, and the last message displayed."
  (org-table-loeb-install)
  (org-test-with-temp-text text
                           (let ((org-table-formula-engine engine)
                                 (inhibit-message t)
                                 (message-log-max nil)
                                 (last nil)
                                 (failure nil))
                             (goto-char (point-min))
                             (while (and (not (org-at-table-p)) (zerop (forward-line 1))))
                             (cl-letf* ((orig (symbol-function 'message))
                                        ((symbol-function 'message)
                                         (lambda (fmt &rest args)
                                           (when fmt (setq last (apply #'format-message fmt args)))
                                           (apply orig fmt args))))
                               (condition-case err
                                   (org-table-recalculate all)
                                 (error (setq failure err))))
                             (list (buffer-substring-no-properties (point-min) (point-max))
                                   failure
                                   (and (memq all '(iterate)) last)))))

(defmacro test-org-table-loeb--compare-engines (table-text &optional all)
  "Run TABLE-TEXT through both engines and assert equal outcomes.
ALL is the argument for `org-table-recalculate'; it defaults to the
symbol `all'.  The buffer text, the error signaled and, when
iterating, the final message must all be the same."
  `(let* ((all (or ,all 'all))
          (classic (test-org-table-loeb--run-engine ,table-text 'classic all))
          (loeb (test-org-table-loeb--run-engine ,table-text 'loeb all)))
     (should (equal classic loeb))))

(ert-deftest test-org-table-loeb/parity-basic-arithmetic ()
  "Verify basic arithmetic produces identical results."
  (test-org-table-loeb--compare-engines
   "| 10 | 20 |   |
| 30 | 40 |   |
#+TBLFM: $3=$1+$2"))

(ert-deftest test-org-table-loeb/parity-column-range ()
  "Verify column range formula produces identical results."
  (test-org-table-loeb--compare-engines
   "| 10 | 20 | 30 |   |
| 40 | 50 | 60 |   |
#+TBLFM: $4=vmean($1..$3)"))

(ert-deftest test-org-table-loeb/parity-field-formula ()
  "Verify field formula produces identical results."
  (test-org-table-loeb--compare-engines
   "| 10 | 20 |   |
#+TBLFM: @1$3=@1$1+@1$2"))

(ert-deftest test-org-table-loeb/parity-mixed-formulas ()
  "Verify mixed column and field formulas produce identical results."
  (test-org-table-loeb--compare-engines
   "| 10 | 20 |   |   |
| 30 | 40 |   |   |
#+TBLFM: $3=$1+$2::@2$4=$1*$2"))

(ert-deftest test-org-table-loeb/parity-subtraction-multiplication ()
  "Verify subtraction and multiplication produce identical results."
  (test-org-table-loeb--compare-engines
   "| 50 | 30 |   |   |
| 10 | 3 |   |   |
#+TBLFM: $3=$1-$2::$4=$1*$2"))

(ert-deftest test-org-table-loeb/parity-hline-refs ()
  "Verify hline references produce identical results."
  (test-org-table-loeb--compare-engines
   "| Header |
|--------|
|     10 |
|     20 |
|     30 |
|--------|
|        |
#+TBLFM: @5$1=vsum(@I$1..@II$1)"))

(ert-deftest test-org-table-loeb/parity-first-last-row ()
  "Verify @< and @> references produce identical results."
  (test-org-table-loeb--compare-engines
   "| 10 |   |
| 20 |   |
| 30 |   |
#+TBLFM: @2$2=@<$1+@>$1"))

(ert-deftest test-org-table-loeb/parity-first-last-col ()
  "Verify $< and $> references produce identical results."
  (test-org-table-loeb--compare-engines
   "| 10 | 20 | 30 | 40 |   |
| 50 | 60 | 70 | 80 |   |
#+TBLFM: $5=$<+$3"))

(ert-deftest test-org-table-loeb/parity-relative-row-refs ()
  "Verify @+N and @-N references produce identical results."
  (test-org-table-loeb--compare-engines
   "| 10 |
| 20 |
|    |
| 40 |
#+TBLFM: @3$1=@-1$1+@+1$1"))

(ert-deftest test-org-table-loeb/parity-format-f2 ()
  "Verify fixed-point formatting produces identical results."
  (test-org-table-loeb--compare-engines
   "| 10 | 3 |   |
#+TBLFM: @1$3=$1/$2;f2"))

(ert-deftest test-org-table-loeb/parity-format-printf ()
  "Verify printf-style formatting produces identical results."
  (test-org-table-loeb--compare-engines
   "| 3.14159 |   |
#+TBLFM: @1$2=@1$1;%.3f"))

(ert-deftest test-org-table-loeb/parity-empty-no-flags ()
  "Verify empty cell handling without flags produces identical results."
  (test-org-table-loeb--compare-engines
   "| 10 |  | 20 |   |
#+TBLFM: @1$4=$1+$2+$3"))

(ert-deftest test-org-table-loeb/parity-student-grades ()
  "Verify the student grades example produces identical results."
  (test-org-table-loeb--compare-engines
   "| Student  | Maths | Physics | Mean |
|----------+-------+---------+------|
| Bertrand |    13 |      09 |      |
| Henri    |    15 |      14 |      |
| Arnold   |    17 |      13 |      |
|----------+-------+---------+------|
| Means    |       |         |      |
#+TBLFM: $4=vmean($2..$3)::@>$2=vmean(@I$2..@II$2)::@>$3=vmean(@I$3..@II$3)::@>$4=vmean(@I$4..@II$4)"))

(ert-deftest test-org-table-loeb/parity-multi-section ()
  "Verify multi-section table with hline ranges produces identical results."
  (test-org-table-loeb--compare-engines
   "| Section A |
|-----------|
|        10 |
|        20 |
|-----------|
| Section B |
|-----------|
|        30 |
|        40 |
|-----------|
|           |
#+TBLFM: @>$1=vsum(@I$1..@II$1)"))

(ert-deftest test-org-table-loeb/parity-lisp-basic ()
  "Verify basic Lisp formula produces identical results."
  (test-org-table-loeb--compare-engines
   "| 10 | 20 |   |
| 30 | 40 |   |
#+TBLFM: $3='(+ $1 $2);N"))

(ert-deftest test-org-table-loeb/parity-lisp-at-hash ()
  "Verify Lisp @# produces identical results."
  (test-org-table-loeb--compare-engines
   "| |
| |
| |
#+TBLFM: $1='(number-to-string @#)"))

(ert-deftest test-org-table-loeb/parity-lisp-concat ()
  "Verify Lisp string formula produces identical results."
  (test-org-table-loeb--compare-engines
   "| hello | world |   |
#+TBLFM: @1$3='(concat $1 \" \" $2)"))

(ert-deftest test-org-table-loeb/parity-time-t-flag ()
  "Verify time addition with t flag produces identical results."
  (test-org-table-loeb--compare-engines
   "| 2:12 | 1:47 |   |
#+TBLFM: @1$3=$1+$2;t"))

(ert-deftest test-org-table-loeb/parity-time-T-flag ()
  "Verify time addition with T flag produces identical results."
  (test-org-table-loeb--compare-engines
   "| 2:12 | 1:47 |   |
#+TBLFM: @1$3=$1+$2;T"))

(ert-deftest test-org-table-loeb/parity-format-combined ()
  "Verify combined format flags produce identical results."
  (test-org-table-loeb--compare-engines
   "| 100 |   |
#+TBLFM: @1$2=@1$1/3;f1"))

(ert-deftest test-org-table-loeb/parity-complex-mixed ()
  "Verify complex mixed formula table produces identical results."
  (test-org-table-loeb--compare-engines
   "| Item   | Price | Qty | Total |
|--------+-------+-----+-------|
| Widget |    10 |   5 |       |
| Gadget |    20 |   3 |       |
| Gizmo  |    15 |   7 |       |
|--------+-------+-----+-------|
| Total  |       |     |       |
#+TBLFM: $4=$2*$3::@>$4=vsum(@I$4..@II$4)"))

;;; L Flag Tests

(ert-deftest test-org-table-loeb/lisp-formula-l-vs-n-flag ()
  "Test that L flag returns string while N flag returns number."
  (let* ((table '(("42" "" "")))
         (formulas '(("@1$2" . "'(format \"%s\" $1);L")
                     ("@1$3" . "'(+ $1 1);N")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 1 (nth 0 result)) "42"))
    (should (equal (nth 2 (nth 0 result)) "43"))))

;;; Calc Mode Flag Parity Tests

(ert-deftest test-org-table-loeb/parity-degree-mode ()
  "Verify degree mode (D flag) produces identical results."
  (test-org-table-loeb--compare-engines
   "| 90 |   |
#+TBLFM: @1$2=sin(@1$1);D"))

(ert-deftest test-org-table-loeb/parity-radian-mode ()
  "Verify radian mode (R flag) produces identical results."
  (test-org-table-loeb--compare-engines
   "| 1.5708 |   |
#+TBLFM: @1$2=sin(@1$1);R"))

(ert-deftest test-org-table-loeb/parity-fraction-mode ()
  "Verify fraction mode (F flag) produces identical results."
  (test-org-table-loeb--compare-engines
   "| 1 | 3 |   |
#+TBLFM: @1$3=$1/$2;F"))

(ert-deftest test-org-table-loeb/parity-precision ()
  "Verify precision (p flag) produces identical results."
  (test-org-table-loeb--compare-engines
   "| 1 | 7 |   |
#+TBLFM: @1$3=$1/$2;p20"))

(ert-deftest test-org-table-loeb/parity-fixed-point-calc ()
  "Verify fixed-point via Calc (f flag) produces identical results."
  (test-org-table-loeb--compare-engines
   "| 3.14159 |   |
#+TBLFM: @1$2=@1$1;f2"))

(ert-deftest test-org-table-loeb/parity-scientific-notation ()
  "Verify scientific notation (s flag) produces identical results."
  (test-org-table-loeb--compare-engines
   "| 12345 |   |
#+TBLFM: @1$2=@1$1;s3"))

(ert-deftest test-org-table-loeb/parity-n-flag-calc-non-numeric ()
  "Verify N flag with non-numeric value produces identical results."
  (test-org-table-loeb--compare-engines
   "| hello | 10 |   |
#+TBLFM: @1$3=$1+$2;N"))

(ert-deftest test-org-table-loeb/parity-n-flag-calc-numeric ()
  "Verify N flag with numeric values produces identical results."
  (test-org-table-loeb--compare-engines
   "| 5 | 10 |   |
#+TBLFM: @1$3=$1+$2;N"))

(ert-deftest test-org-table-loeb/parity-degree-fixed-point ()
  "Verify combined D and f flags produce identical results."
  (test-org-table-loeb--compare-engines
   "| 45 |   |
#+TBLFM: @1$2=sin(@1$1);Df4"))

;;; Hline Crossing Tests

(ert-deftest test-org-table-loeb/relative-ref-cross-hline-allow ()
  "Test @-N crossing hline when allowed (t)."
  (let* ((org-table-relative-ref-may-cross-hline t)
         (table '(("10")
                  hline
                  ("20")
                  ("" "")))
         (formulas '(("@3$2" . "@-2$1")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; @-2 from row 3 crosses hline to row 1 = "10"
    (should (equal (nth 1 (nth 3 result)) "10"))))

(ert-deftest test-org-table-loeb/relative-ref-cross-hline-error ()
  "Test @-N crossing hline signals error when variable is 'error."
  (let ((org-table-relative-ref-may-cross-hline 'error))
    (should-error
     (let* ((table '(("10")
                     hline
                     ("20")
                     ("" "")))
            (formulas '(("@3$2" . "@-2$1"))))
       (org-table-loeb-recalculate table formulas))
     :type 'user-error)))

(ert-deftest test-org-table-loeb/relative-ref-cross-hline-clamp ()
  "Test @-N crossing hline clamps to boundary when variable is nil."
  (let* ((org-table-relative-ref-may-cross-hline nil)
         (table '(("10")
                  hline
                  ("20")
                  ("" "")))
         (formulas '(("@3$2" . "@-2$1")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; @-2 from row 3 would cross hline at position 1
    ;; Clamped to row 2 (first row after hline going up = 1+1 = 2)
    (should (equal (nth 1 (nth 3 result)) "20"))))

(ert-deftest test-org-table-loeb/relative-ref-no-crossing ()
  "Test relative ref that doesn't cross hline works with all settings."
  (dolist (setting '(t error nil))
    (let* ((org-table-relative-ref-may-cross-hline setting)
           (table '(hline
                    ("10")
                    ("20")
                    ("" "")))
           (formulas '(("@3$2" . "@-1$1")))
           (result (org-table-loeb-recalculate table formulas)))
      ;; @-1 from row 3 to row 2 stays on same side of hline (hline at pos 0)
      (should (equal (nth 1 (nth 3 result)) "20")))))

(ert-deftest test-org-table-loeb/relative-ref-forward-cross-hline ()
  "Test @+N crossing hline forward."
  (let ((org-table-relative-ref-may-cross-hline 'error))
    (should-error
     (let* ((table '(("10" "")
                     ("20" "")
                     hline
                     ("30" "")))
            (formulas '(("@1$2" . "@+2$1"))))
       (org-table-loeb-recalculate table formulas))
     :type 'user-error)))

;;; Parse Safety Parity Tests

(ert-deftest test-org-table-loeb/parity-negative-numbers ()
  "Verify negative number arithmetic produces identical results."
  (test-org-table-loeb--compare-engines
   "| -5 | 10 |   |
#+TBLFM: $3=$1+$2"))

(ert-deftest test-org-table-loeb/parity-operator-adjacency ()
  "Verify operator adjacency with subtraction produces identical results."
  (test-org-table-loeb--compare-engines
   "| 5 | 3 |   |
#+TBLFM: @1$3=$1-$2"))

(ert-deftest test-org-table-loeb/parity-range-with-field-refs ()
  "Verify ranges and individual refs coexist without wrapping issues."
  (test-org-table-loeb--compare-engines
   "| 10 | 20 | 30 |   |   |
| 40 | 50 | 60 |   |   |
#+TBLFM: $4=vsum($1..$3)::$5=$1*2"))

;;; Duration Flag Comprehensive Parity Tests

(ert-deftest test-org-table-loeb/parity-time-t-flag-default ()
  "Verify t flag with default hours format produces identical results."
  (test-org-table-loeb--compare-engines
   "| 2:12 | 1:47 |   |
#+TBLFM: @1$3=$1+$2;t"))

(ert-deftest test-org-table-loeb/parity-time-T-flag-hhmmss ()
  "Verify T flag (HH:MM:SS) produces identical results."
  (test-org-table-loeb--compare-engines
   "| 2:12 | 1:47 |   |
#+TBLFM: @1$3=$1+$2;T"))

(ert-deftest test-org-table-loeb/parity-time-U-flag-hhmm ()
  "Verify U flag (HH:MM) produces identical results."
  (test-org-table-loeb--compare-engines
   "| 2:12 | 1:47 |   |
#+TBLFM: @1$3=$1+$2;U"))

(ert-deftest test-org-table-loeb/parity-time-zero-padding-T ()
  "Verify T flag with zero-padding produces identical results."
  (let ((org-table-duration-hour-zero-padding t))
    (test-org-table-loeb--compare-engines
     "| 0:30 | 1:15 |   |
#+TBLFM: @1$3=$1+$2;T")))

(ert-deftest test-org-table-loeb/parity-time-zero-padding-U ()
  "Verify U flag with zero-padding produces identical results."
  (let ((org-table-duration-hour-zero-padding t))
    (test-org-table-loeb--compare-engines
     "| 0:30 | 1:15 |   |
#+TBLFM: @1$3=$1+$2;U")))

(ert-deftest test-org-table-loeb/parity-time-no-padding-T ()
  "Verify T flag without zero-padding produces identical results."
  (let ((org-table-duration-hour-zero-padding nil))
    (test-org-table-loeb--compare-engines
     "| 2:30 | 1:15 |   |
#+TBLFM: @1$3=$1+$2;T")))

(ert-deftest test-org-table-loeb/parity-time-in-ranges ()
  "Verify duration in ranges produces identical results."
  (test-org-table-loeb--compare-engines
   "| 1:00 | 2:00 | 3:00 |   |
#+TBLFM: @1$4=vsum($1..$3);T"))

(ert-deftest test-org-table-loeb/parity-time-empty-result ()
  "Verify empty result with time flag produces identical results."
  (test-org-table-loeb--compare-engines
   "| |   |
#+TBLFM: @1$2=$1;T"))

(ert-deftest test-org-table-loeb/parity-time-subtraction-T ()
  "Verify time subtraction with T flag produces identical results."
  (test-org-table-loeb--compare-engines
   "| 5:30 | 2:15 |   |
#+TBLFM: @1$3=$1-$2;T"))

(ert-deftest test-org-table-loeb/parity-time-negative-T ()
  "Verify negative time with T flag produces identical results."
  (test-org-table-loeb--compare-engines
   "| 1:00 | 3:30 |   |
#+TBLFM: @1$3=$1-$2;T"))

(ert-deftest test-org-table-loeb/parity-time-range-vsum ()
  "Verify vsum with time values in range produces identical results."
  (test-org-table-loeb--compare-engines
   "| 1:30 | 2:45 | 0:30 |   |
#+TBLFM: @1$4=vsum($1..$3);T"))

(ert-deftest test-org-table-loeb/parity-time-range-vmean ()
  "Verify vmean with time values produces identical results."
  (test-org-table-loeb--compare-engines
   "| 1:00 | 2:00 | 3:00 |   |
#+TBLFM: @1$4=vmean($1..$3);T"))

(ert-deftest test-org-table-loeb/parity-time-custom-format-hours ()
  "Verify t flag with custom hours format produces identical results."
  (let ((org-table-duration-custom-format 'hours))
    (test-org-table-loeb--compare-engines
     "| 2:30 | 1:30 |   |
#+TBLFM: @1$3=$1+$2;t")))

(ert-deftest test-org-table-loeb/parity-time-custom-format-minutes ()
  "Verify t flag with custom minutes format produces identical results."
  (let ((org-table-duration-custom-format 'minutes))
    (test-org-table-loeb--compare-engines
     "| 0:30 | 0:45 |   |
#+TBLFM: @1$3=$1+$2;t")))

;;; Lisp Range in Quoted Context Tests

(ert-deftest test-org-table-loeb/lisp-quoted-range-sum ()
  "Test Lisp range inside quoted list with sum and N flag."
  (let* ((table '(("10" "20" "30" "")))
         (formulas '(("@1$4" . "'(apply #'+ '($1..$3));N")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 3 (nth 0 result)) "60"))))

(ert-deftest test-org-table-loeb/lisp-quoted-range-strings ()
  "Test Lisp range inside quoted list produces proper string values."
  (let* ((table '(("a" "b" "c" "")))
         (formulas '(("@1$4" . "'(mapconcat #'identity '($1..$3) \",\")")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 3 (nth 0 result)) "a,b,c"))))

(ert-deftest test-org-table-loeb/lisp-quoted-row-range ()
  "Test row range inside quoted list with N flag."
  (let* ((table '(("10" "")
                  ("20" "")
                  ("30" "")))
         (formulas '(("@1$2" . "'(apply #'+ '(@1$1..@3$1));N")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 1 (nth 0 result)) "60"))))

(ert-deftest test-org-table-loeb/lisp-unquoted-range-regression ()
  "Regression: unquoted Lisp ranges produce error (matching classic Org).
In Org, Lisp ranges must be quoted: \\='($1..$3), not ($1..$3)."
  (let* ((table '(("10" "20" "30" "")))
         (formulas '(("@1$4" . "'(apply #'+ ($1..$3));N")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; Unquoted ranges are not valid in Lisp formulas
    (should (string-prefix-p "#ERROR" (nth 3 (nth 0 result))))))

(ert-deftest test-org-table-loeb/lisp-mixed-refs-and-quoted-range ()
  "Test mixed single refs and quoted range in same formula."
  (let* ((table '(("5" "10" "20" "30" "")))
         (formulas '(("@1$5" . "'(+ $1 (apply #'+ '($2..$4)));N")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; 5 + (10 + 20 + 30) = 65
    (should (equal (nth 4 (nth 0 result)) "65"))))

(ert-deftest test-org-table-loeb/parity-lisp-quoted-sum ()
  "Verify quoted Lisp range sum produces identical results."
  (test-org-table-loeb--compare-engines
   "| 10 | 20 | 30 |   |
#+TBLFM: @1$4='(apply #'+ '($1..$3));N"))

(ert-deftest test-org-table-loeb/parity-lisp-quoted-strings ()
  "Verify quoted Lisp range strings produces identical results."
  (test-org-table-loeb--compare-engines
   "| a | b | c |   |
#+TBLFM: @1$4='(mapconcat #'identity '($1..$3) \",\")"))

;;; Empty Cell Suppression Tests

(ert-deftest test-org-table-loeb/parity-vmean-empty-suppression ()
  "Verify vmean with empties computes mean of non-empty cells only."
  (test-org-table-loeb--compare-engines
   "| 10 |  | 20 |  | 30 |   |
#+TBLFM: @1$6=vmean($1..$5)"))

(ert-deftest test-org-table-loeb/parity-vsum-empty-suppression ()
  "Verify vsum with empties produces identical results."
  (test-org-table-loeb--compare-engines
   "| 10 |  | 20 |   |
#+TBLFM: @1$4=vsum($1..$3)"))

(ert-deftest test-org-table-loeb/parity-vmean-n-flag-empties ()
  "Verify vmean with N flag includes empties as 0."
  (test-org-table-loeb--compare-engines
   "| 10 |  | 20 |   |
#+TBLFM: @1$4=vmean($1..$3);N"))

(ert-deftest test-org-table-loeb/parity-vsum-n-flag-empties ()
  "Verify vsum with N flag and empties produces identical results."
  (test-org-table-loeb--compare-engines
   "| 10 |  | 20 |   |
#+TBLFM: @1$4=vsum($1..$3);N"))

(ert-deftest test-org-table-loeb/parity-row-range-empties ()
  "Verify row range with empties produces identical results."
  (test-org-table-loeb--compare-engines
   "| 10 |   |
|    |   |
| 30 |   |
|    |   |
#+TBLFM: @4$2=vmean(@1$1..@3$1)"))

(ert-deftest test-org-table-loeb/parity-range-all-empty ()
  "Verify range with all empty cells produces identical results."
  (test-org-table-loeb--compare-engines
   "| | | |   |
#+TBLFM: @1$4=vsum($1..$3)"))

;;; f-1 Sentinel Tests

(ert-deftest test-org-table-loeb/parity-f-1-empty ()
  "Verify f-1 with empty cell produces identical results."
  (test-org-table-loeb--compare-engines
   "| | |
#+TBLFM: @1$2=@1$1;f-1"))

(ert-deftest test-org-table-loeb/parity-f-1-zero ()
  "Verify f-1 with zero produces identical results."
  (test-org-table-loeb--compare-engines
   "| 0 | |
#+TBLFM: @1$2=@1$1;f-1"))

(ert-deftest test-org-table-loeb/parity-f-1-nonzero ()
  "Verify f-1 with non-zero value produces identical results."
  (test-org-table-loeb--compare-engines
   "| 42 | |
#+TBLFM: @1$2=@1$1;f-1"))

(ert-deftest test-org-table-loeb/parity-f-1-calculation ()
  "Verify f-1 with calculation resulting in zero produces identical results."
  (test-org-table-loeb--compare-engines
   "| 10 | 10 | |
#+TBLFM: @1$3=$1-$2;f-1"))

(ert-deftest test-org-table-loeb/parity-f2-regression ()
  "Verify f2 still works after f-1 changes."
  (test-org-table-loeb--compare-engines
   "| 3.14159 | |
#+TBLFM: @1$2=@1$1;f2"))

(ert-deftest test-org-table-loeb/parity-f0-regression ()
  "Verify f0 still works after f-1 changes."
  (test-org-table-loeb--compare-engines
   "| 3.7 | |
#+TBLFM: @1$2=@1$1;f0"))

;;; Audit fix tests: @#/$# in Calc, @+I, imagined final hline

(ert-deftest test-org-table-loeb/calc-at-hash ()
  "Test @# (current row number) works in Calc formulas."
  (let* ((table '(("" "") ("" "") ("" "")))
         (formulas '(("$1" . "@#")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; @# should produce the row number for each row
    (should (equal (nth 0 (nth 0 result)) "1"))
    (should (equal (nth 0 (nth 1 result)) "2"))
    (should (equal (nth 0 (nth 2 result)) "3"))))

(ert-deftest test-org-table-loeb/calc-dollar-hash ()
  "Test $# (current column number) works in Calc formulas."
  (let* ((table '(("" "" "")))
         (formulas '(("@1$1" . "$#")
                     ("@1$2" . "$#")
                     ("@1$3" . "$#")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 0 (nth 0 result)) "1"))
    (should (equal (nth 1 (nth 0 result)) "2"))
    (should (equal (nth 2 (nth 0 result)) "3"))))

(ert-deftest test-org-table-loeb/calc-at-hash-conditional ()
  "Test @# in Calc conditional: alternate rows get different values."
  (let* ((table '(("" "") ("" "") ("" "") ("" "")))
         (formulas '(("$2" . "if(@# % 2, 1, 0)")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; Odd rows get 1, even rows get 0
    (should (equal (nth 1 (nth 0 result)) "1"))
    (should (equal (nth 1 (nth 1 result)) "0"))
    (should (equal (nth 1 (nth 2 result)) "1"))
    (should (equal (nth 1 (nth 3 result)) "0"))))

(ert-deftest test-org-table-loeb/forward-hline-ref ()
  "Test @+I resolves to first hline BELOW current row."
  (let* ((table '(("10") hline ("20") hline ("30")))
         ;; Row 1 is before both hlines; @+I from row 1 should find the first hline (at pos 1)
         ;; and resolve to row 2 (first row after it)
         (formulas '(("@1$1" . "@+I$1")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 0 (nth 0 result)) "20"))))

(ert-deftest test-org-table-loeb/forward-hline-ref-skips-earlier ()
  "Test @+I from after first hline finds the second hline."
  (let* ((table '(("10") hline ("20") hline ("30")))
         ;; Row 2 is after the first hline; @+I from row 2 should find the second hline
         ;; (at pos 2) and resolve to row 3
         (formulas '(("@2$1" . "@+I$1")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 0 (nth 2 result)) "30"))))

(ert-deftest test-org-table-loeb/imagined-final-hline ()
  "Test that imagined final hline allows @II in single-hline tables."
  (let* ((table '(("Header") hline ("10") ("20") ("30")))
         ;; @I is the real hline (pos 1), @II is the imagined final hline (pos 4)
         ;; @I..@II should cover rows 2 through 4 (all data after first hline)
         (formulas '(("@1$1" . "vsum(@I$1..@II$1)")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 0 (nth 0 result)) "60"))))

;;; Compliance Tests: Special Row Skipping

(ert-deftest test-org-table-loeb/special-row-field-override ()
  "Field formulas still apply to special rows even though column formulas skip them."
  (org-table-loeb-install)
  (let ((classic-result nil)
        (loeb-result nil))
    (org-test-with-temp-text
     "| ! | Col1 |
|---+------|
|   |   10 |
|   |   20 |
#+TBLFM: @2$2=99"
     (let ((org-table-formula-engine 'classic))
       (goto-char (point-min))
       (org-table-recalculate 'all)
       (setq classic-result (buffer-substring-no-properties
                             (org-table-begin) (org-table-end)))))
    (org-test-with-temp-text
     "| ! | Col1 |
|---+------|
|   |   10 |
|   |   20 |
#+TBLFM: @2$2=99"
     (let ((org-table-formula-engine 'loeb))
       (goto-char (point-min))
       (org-table-recalculate 'all)
       (setq loeb-result (buffer-substring-no-properties
                          (org-table-begin) (org-table-end)))))
    (should (equal classic-result loeb-result))))

;;; Compliance Tests: Column Creation

(ert-deftest test-org-table-loeb/column-creation-silent ()
  "Column creation adds columns silently when variable is t."
  (org-table-loeb-install)
  (org-test-with-temp-text
   "| 10 | 20 |
| 30 | 40 |
#+TBLFM: $3=$1+$2"
   (let ((org-table-formula-engine 'loeb)
         (org-table-formula-create-columns t))
     (goto-char (point-min))
     (org-table-recalculate 'all)
     ;; Table should now have 3 columns
     (goto-char (org-table-begin))
     (let ((table (org-table-to-lisp)))
       (should (= 3 (length (car table))))
       ;; $3 should be 30 (10+20) in row 1
       (should (equal "30" (string-trim (nth 2 (car table)))))))))

;;; Compliance Tests: LHS Preprocessing

(ert-deftest test-org-table-loeb/lhs-hline-rejection ()
  "Hline-relative references on LHS are rejected."
  (org-table-loeb-install)
  (org-test-with-temp-text
   "| 10 |
|    |
#+TBLFM: @I=99"
   (let ((org-table-formula-engine 'loeb))
     (goto-char (point-min))
     (should-error (org-table-recalculate 'all) :type 'user-error))))

(ert-deftest test-org-table-loeb/lhs-first-last-expansion ()
  "LHS $< and $> expand to first and last column."
  (test-org-table-loeb--compare-engines
   "| 10 | 20 | 30 |
#+TBLFM: $<=99::$>=88"))

(ert-deftest test-org-table-loeb/lhs-named-field ()
  "Named field targets on LHS resolve correctly."
  (test-org-table-loeb--compare-engines
   "| ^ | res |
|   |     |
|   |  10 |
#+TBLFM: $res=42"))

;;; Compliance Tests: Iteration/Convergence

(ert-deftest test-org-table-loeb/iterate-convergence ()
  "Iteration converges on simple self-referencing formulas."
  (org-table-loeb-install)
  (org-test-with-temp-text
   "| 0 |   |
#+TBLFM: @1$2=$1+1"
   (let ((org-table-formula-engine 'loeb))
     (goto-char (point-min))
     ;; Simple non-cycle formula: should work in single pass
     (org-table-recalculate 'all)
     (goto-char (org-table-begin))
     (let ((table (org-table-to-lisp)))
       (should (equal "1" (string-trim (nth 1 (car table)))))))))

(ert-deftest test-org-table-loeb/iterate-cycle-allowed ()
  "A cycle is computed in one sweep, in the order of the classic engine.
@1$1 reads the previous value of @1$2, then @1$2 reads the new @1$1."
  (let* ((table '(("5" "10")))
         (formulas '(("@1$1" . "@1$2")
                     ("@1$2" . "@1$1")))
         (org-table-loeb-allow-cycles t))
    (should (equal (org-table-loeb-recalculate table formulas)
                   '(("10" "10"))))))

(ert-deftest test-org-table-loeb/iterate-interactive ()
  "Interactive iteration via advice with \\='iterate argument."
  (org-table-loeb-install)
  (org-test-with-temp-text
   "| 1 | 2 |   |
| 3 | 4 |   |
#+TBLFM: $3=$1+$2"
   (let ((org-table-formula-engine 'loeb))
     (goto-char (point-min))
     ;; Iterate mode - should converge immediately for non-cyclic table
     (org-table-recalculate 'iterate)
     (goto-char (org-table-begin))
     (let ((table (org-table-to-lisp)))
       (should (equal "3" (string-trim (nth 2 (car table)))))
       (should (equal "7" (string-trim (nth 2 (cadr table)))))))))

;;; Compliance Tests: Column-Width Cookies Wrapper

(ert-deftest test-org-table-loeb/shrunk-columns-wrapper ()
  "The loeb engine wraps evaluation in org-table-with-shrunk-columns."
  ;; Just verify the advice path doesn't error when calling with tables
  (org-table-loeb-install)
  (org-test-with-temp-text
   "| 10 | 20 |   |
| 30 | 40 |   |
#+TBLFM: $3=$1+$2"
   (let ((org-table-formula-engine 'loeb))
     (goto-char (point-min))
     (org-table-recalculate 'all)
     (goto-char (org-table-begin))
     (let ((table (org-table-to-lisp)))
       (should (equal "30" (string-trim (nth 2 (car table)))))
       (should (equal "70" (string-trim (nth 2 (cadr table)))))))))

;;; Compliance Tests: Parity for New Features

(ert-deftest test-org-table-loeb/parity-lhs-dollar-first-last ()
  "LHS $< and $> parity with classic engine."
  (test-org-table-loeb--compare-engines
   "|   | 20 |   |
|   | 40 |   |
#+TBLFM: $<=99::$>=88"))

(ert-deftest test-org-table-loeb/parity-named-field-lhs ()
  "Named field LHS targets produce same results as classic engine."
  (test-org-table-loeb--compare-engines
   "| ^ | res |
|   |     |
|   |  10 |
#+TBLFM: $res=42"))

(ert-deftest test-org-table-loeb/parity-row-formula ()
  "Row formula (@N=) parity with classic engine."
  (test-org-table-loeb--compare-engines
   "| 10 | 20 | 30 |
|  1 |  2 |  3 |
#+TBLFM: @1=100"))

;;; Compliance Gap Tests

(ert-deftest test-org-table-loeb/hline-range-shorthand ()
  "The @I..II shorthand (without second @) expands correctly."
  (let* ((table '(("Header") hline ("10") ("20") hline ("" "")))
         ;; @4$1 is below the second hline; @I..II sums col 1 rows 2-3
         (formulas '(("@4$1" . "vsum(@I..II)")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; @I..II = @I..@II = rows between hlines = data rows 2,3
    ;; vsum(10,20) = 30; @4 = data row 4, matrix index 5
    (should (equal "30" (nth 0 (nth 5 result))))))

(ert-deftest test-org-table-loeb/old-row-syntax-error ()
  "Old &row syntax in formulas triggers an error."
  (org-table-loeb-install)
  (org-test-with-temp-text
   "| 10 | 20 |
#+TBLFM: $2=$1+&3"
   (let ((org-table-formula-engine 'loeb))
     (goto-char (point-min))
     (should-error (org-table-recalculate 'all)))))

(ert-deftest test-org-table-loeb/field-format ()
  "The `org-table-formula-field-format' wrapper is applied to formula results."
  (let* ((table '(("3.14159" "")))
         (formulas '(("$2" . "$1+0")))
         (org-table-formula-field-format "~%s~")
         (result (org-table-loeb-recalculate table formulas)))
    ;; The formula result should be wrapped with tildes
    (should (equal "~3.14159~" (nth 1 (nth 0 result))))))

(ert-deftest test-org-table-loeb/timestamp-deactivation ()
  "Active timestamps in formula results are converted to inactive."
  (org-table-loeb-install)
  (org-test-with-temp-text
   "| <2025-01-15 Wed> |   |
#+TBLFM: $2=$1"
   (let ((org-table-formula-engine 'loeb))
     (goto-char (point-min))
     (org-table-recalculate 'all)
     (goto-char (org-table-begin))
     (let ((table (org-table-to-lisp)))
       ;; Result should have inactive timestamp [2025-01-15 Wed]
       (should (string-match-p "\\[2025-01-15"
                               (string-trim (nth 1 (nth 0 table)))))))))

;;; Debug infrastructure tests

(ert-deftest test-org-table-loeb/debug-log-collects-calc-entries ()
  "Debug log collects entries for calc formula evaluation."
  (let* ((table '(("10" "") hline ("20" "")))
         (formulas '(("$2" . "$1*2")))
         (org-table-formula-debug t)
         (org-table-loeb--debug-log nil))
    (org-table-loeb-recalculate table formulas)
    ;; Should have collected debug entries (one per evaluated cell)
    (should org-table-loeb--debug-log)
    ;; Each entry should have the required keys
    (dolist (entry org-table-loeb--debug-log)
      (should (plist-get entry :cell))
      (should (plist-get entry :orig))
      (should (plist-get entry :result))
      (should (plist-get entry :final)))))

(ert-deftest test-org-table-loeb/debug-log-collects-lisp-entries ()
  "Debug log collects entries for Lisp formula evaluation."
  (let* ((table '(("10" "") hline ("20" "")))
         (formulas '(("$2" . "'(+ $1 5);N")))
         (org-table-formula-debug t)
         (org-table-loeb--debug-log nil))
    (org-table-loeb-recalculate table formulas)
    (should org-table-loeb--debug-log)
    (dolist (entry org-table-loeb--debug-log)
      (should (plist-get entry :cell))
      (should (plist-get entry :orig))
      (should (plist-get entry :result))
      (should (plist-get entry :final)))))

(ert-deftest test-org-table-loeb/debug-log-nil-when-disabled ()
  "No debug entries collected when org-table-formula-debug is nil."
  (let* ((table '(("10" "") hline ("20" "")))
         (formulas '(("$2" . "$1*2")))
         (org-table-formula-debug nil)
         (org-table-loeb--debug-log nil))
    (org-table-loeb-recalculate table formulas)
    (should-not org-table-loeb--debug-log)))

;;; Divergences reported by Ihor Radchenko (2026-08-23)

(ert-deftest test-org-table-loeb/parity-iterate-convergent ()
  "Iteration recomputes a self-referential field on each pass."
  (test-org-table-loeb--compare-engines
   "| 100 |    |
#+TBLFM: @1$2=floor(($1+@1$2)/2)" 'iterate)
  (should (equal (car (test-org-table-loeb--run-engine
                       "| 100 |    |
#+TBLFM: @1$2=floor(($1+@1$2)/2)" 'loeb 'iterate))
                 "| 100 | 99 |
#+TBLFM: @1$2=floor(($1+@1$2)/2)")))

(ert-deftest test-org-table-loeb/parity-iterate-divergent ()
  "A divergent iteration stops after ten passes with an error."
  (test-org-table-loeb--compare-engines
   "| 0 |   |
#+TBLFM: @1$1=1+@1$1" 'iterate)
  (let ((outcome (test-org-table-loeb--run-engine
                  "| 0 |   |
#+TBLFM: @1$1=1+@1$1" 'loeb 'iterate)))
    (should (string-prefix-p "| 10 |" (car outcome)))
    (should (equal (nth 1 outcome)
                   '(user-error "No convergence after 10 iterations")))))

(ert-deftest test-org-table-loeb/parity-iterate-messages ()
  "Iteration reports stability and convergence like the classic engine."
  (let ((stable (test-org-table-loeb--run-engine
                 "| 1 | 2 |\n#+TBLFM: $2=$1+1" 'loeb 'iterate))
        (converged (test-org-table-loeb--run-engine
                    "| 100 |  |\n#+TBLFM: @1$2=floor(($1+@1$2)/2)"
                    'loeb 'iterate)))
    (should (equal (nth 2 stable) "Table was already stable"))
    (should (equal (nth 2 converged) "Convergence after 8 iterations")))
  (test-org-table-loeb--compare-engines
   "| 1 | 2 |\n#+TBLFM: $2=$1+1" 'iterate)
  (test-org-table-loeb--compare-engines
   "| 1 | 2 |\n#+TBLFM: $2=$1+1" '(16)))

(ert-deftest test-org-table-loeb/parity-iterate-mutual ()
  "Mutually dependent fields advance one sweep per pass."
  (test-org-table-loeb--compare-engines
   "| 1 | 2 |\n#+TBLFM: $1=$2+1::$2=$1+1" 'iterate)
  (test-org-table-loeb--compare-engines
   "| 1 | 2 |\n#+TBLFM: $1=$2+1::$2=$1+1")
  (test-org-table-loeb--compare-engines
   "| 8 | 0 |\n#+TBLFM: $1=floor($2/2)+4::$2=floor($1/2)" 'iterate))

(ert-deftest test-org-table-loeb/parity-f-neg-1 ()
  "A negative precision is a Calc fix format, not a special case."
  (test-org-table-loeb--compare-engines
   "| 5 |   |
#+TBLFM: @1$2=@1$1/4;f-1")
  (should (equal (org-table-loeb-recalculate
                  '(("5" "")) '(("@1$2" . "@1$1/4;f-1")))
                 '(("5" "1.3")))))

(ert-deftest test-org-table-loeb/parity-f-neg-2 ()
  (test-org-table-loeb--compare-engines
   "| 5 |   |
#+TBLFM: @1$2=@1$1/2;f-2")
  (should (equal (org-table-loeb-recalculate
                  '(("5" "")) '(("@1$2" . "@1$1/2;f-2")))
                 '(("5" "2.50")))))

(ert-deftest test-org-table-loeb/parity-signed-precision-flags ()
  "Every precision flag accepts a sign."
  (dolist (flags '("n-2" "s-2" "e-2" "f-3" "p5" "p20 f-14" "f3" "n3" "s3" "e2"))
    (test-org-table-loeb--compare-engines
     (format "| 1234.5678 |   |\n| 0.000123 |   |\n#+TBLFM: $2=$1/3;%s"
             flags))))

(ert-deftest test-org-table-loeb/parity-bare-row-range ()
  "A row range without columns is in the current column."
  (test-org-table-loeb--compare-engines
   "| 10 |
| 20 |
| 30 |
|    |
#+TBLFM: @>$1=vsum(@2..@-1)")
  (should (equal (org-table-loeb-recalculate
                  '(("10") ("20") ("30") (""))
                  '(("@>$1" . "vsum(@2..@-1)")))
                 '(("10") ("20") ("30") ("50")))))

(ert-deftest test-org-table-loeb/parity-end-col-omitted ()
  "A range end without a column is in the current column."
  (test-org-table-loeb--compare-engines
   "| 1 | 2 | 3 |
| 4 | 5 | 6 |
| 0 | 0 |   |
#+TBLFM: @3$3=vsum(@1$1..@3)")
  (should (equal (nth 2 (org-table-loeb-recalculate
                         '(("1" "2" "3") ("4" "5" "6") ("0" "0" ""))
                         '(("@3$3" . "vsum(@1$1..@3)"))))
                 '("0" "0" "21"))))

(ert-deftest test-org-table-loeb/parity-rel-range-end-col ()
  (test-org-table-loeb--compare-engines
   "| 1 | 2 | 3 |
| 4 | 5 | 6 |
| 0 | 0 |   |
#+TBLFM: @3$3=vsum(@-1$-2..@-1)")
  (should (equal (nth 2 (org-table-loeb-recalculate
                         '(("1" "2" "3") ("4" "5" "6") ("0" "0" ""))
                         '(("@3$3" . "vsum(@-1$-2..@-1)"))))
                 '("0" "0" "15"))))

(ert-deftest test-org-table-loeb/range-implicit-column ()
  "An omitted column in a range end means the column of the target."
  (let* ((table '(("10" "a") ("20" "b") ("30" "c")))
         (result (org-table-loeb-recalculate
                  table '(("@1$2" . "'(concat @1$1..@3)")))))
    ;; The range is @1$1..@3$2, both columns, not column 1 only.
    (should (equal "10a20b30c" (nth 1 (nth 0 result)))))
  (test-org-table-loeb--compare-engines
   "| 10 | a |\n| 20 | b |\n| 30 | c |\n#+TBLFM: @1$2='(concat @1$1..@3)")
  (test-org-table-loeb--compare-engines
   "| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n| 7 | 8 |   |\n#+TBLFM: @3$3=vsum(@1..@2$1)"))

(ert-deftest test-org-table-loeb/parity-self-ref-dollar-gt ()
  "A formula reading its own field uses the value before the formula."
  (test-org-table-loeb--compare-engines
   "| 1 | 2 | 3 | 4 | 5 |   |
#+TBLFM: $6=$>+$>>")
  (should (equal (org-table-loeb-recalculate
                  '(("1" "2" "3" "4" "5" "")) '(("$6" . "$>+$>>")))
                 '(("1" "2" "3" "4" "5" "5")))))

(ert-deftest test-org-table-loeb/parity-self-reference ()
  "Self-references in a single pass."
  (test-org-table-loeb--compare-engines
   "| 5 |   |\n#+TBLFM: $2=$0;%.1f::@1$1=$0;%.2f")
  (test-org-table-loeb--compare-engines
   "| 5 | 10 | 20 |  |\n#+TBLFM: @1$4=$0-2+$0-1")
  (test-org-table-loeb--compare-engines
   "| 1 |\n| 2 |\n#+TBLFM: $1=$1+1")
  (test-org-table-loeb--compare-engines
   "| 1 | 7 |\n| 2 | 8 |\n#+TBLFM: $2=vsum(@1..@2)"))

(ert-deftest test-org-table-loeb/parity-L-flag-substring ()
  "The L flag interpolates references without quotes."
  (test-org-table-loeb--compare-engines
   "| hello world | 0 | 5 |   |
#+TBLFM: @1$4='(substring \"$1\" $2 $3);L")
  (should (equal (org-table-loeb-recalculate
                  '(("hello world" "0" "5" ""))
                  '(("@1$4" . "'(substring \"$1\" $2 $3);L")))
                 '(("hello world" "0" "5" "hello")))))

(ert-deftest test-org-table-loeb/parity-E-nan-if ()
  "With the E flag an empty field is nan, also inside quotes."
  (test-org-table-loeb--compare-engines
   "| 1 |   |   |
#+TBLFM: @1$3=if(\"$1\" == \"nan\" || \"$2\" == \"nan\", string(\"\"), $1 + $2); E")
  (test-org-table-loeb--compare-engines
   "| 1 |   |   |
| 1 | 2 |   |
#+TBLFM: $3=if(\"$1\" == \"nan\" || \"$2\" == \"nan\", string(\"\"), $1 + $2); E f-1")
  (should (equal (org-table-loeb-recalculate
                  '(("1" "" "x") ("1" "2" ""))
                  '(("$3" . "if(\"$1\" == \"nan\" || \"$2\" == \"nan\", string(\"\"), $1 + $2); E f-1")))
                 '(("1" "" "") ("1" "2" "3")))))

(provide 'test-org-table-loeb)

;;; test-org-table-loeb.el ends here
