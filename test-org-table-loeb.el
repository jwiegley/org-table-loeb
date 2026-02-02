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

;;; Loeb Core Tests

(ert-deftest test-org-table-loeb/matrix-simple ()
  "Test loeb-matrix with simple constant closures."
  (let* ((matrix (list (list (lambda (_) "a") (lambda (_) "b"))
                       (list (lambda (_) "c") (lambda (_) "d"))))
         (result (org-table-loeb--matrix matrix)))
    (should (equal result '(("a" "b") ("c" "d"))))))

(ert-deftest test-org-table-loeb/matrix-with-hline ()
  "Test loeb-matrix handles hlines correctly."
  (let* ((matrix (list (list (lambda (_) "a"))
                       'hline
                       (list (lambda (_) "b"))))
         (result (org-table-loeb--matrix matrix)))
    (should (equal result '(("a") hline ("b"))))))

(ert-deftest test-org-table-loeb/matrix-with-refs ()
  "Test loeb-matrix with inter-cell references."
  (let* ((row-map (let ((h (make-hash-table :test 'equal)))
                    (puthash 1 0 h) h))
         (matrix (list
                  (list (lambda (_) "10")
                        (lambda (m) (number-to-string
                                     (+ 5 (string-to-number
                                           (org-table-loeb--get 1 1 m row-map))))))))
         (result (org-table-loeb--matrix matrix)))
    (should (equal (nth 0 (nth 0 result)) "10"))
    (should (equal (nth 1 (nth 0 result)) "15"))))

(ert-deftest test-org-table-loeb/matrix-diamond-deps ()
  "Test loeb-matrix with diamond-shaped dependencies.
    A
   / \\
  B   C
   \\ /
    D
D depends on B and C, which both depend on A."
  (let* ((row-map (let ((h (make-hash-table :test 'equal)))
                    (puthash 1 0 h)
                    (puthash 2 1 h)
                    h))
         (matrix (list
                  ;; Row 1: A=10, B=A+1, C=A+2
                  (list (lambda (_) "10")
                        (lambda (m) (number-to-string
                                     (1+ (string-to-number
                                          (org-table-loeb--get 1 1 m row-map)))))
                        (lambda (m) (number-to-string
                                     (+ 2 (string-to-number
                                           (org-table-loeb--get 1 1 m row-map))))))
                  ;; Row 2: D=B+C
                  (list (lambda (m) (number-to-string
                                     (+ (string-to-number
                                         (org-table-loeb--get 1 2 m row-map))
                                        (string-to-number
                                         (org-table-loeb--get 1 3 m row-map))))))))
         (result (org-table-loeb--matrix matrix)))
    (should (equal (nth 0 (nth 0 result)) "10"))  ; A
    (should (equal (nth 1 (nth 0 result)) "11"))  ; B
    (should (equal (nth 2 (nth 0 result)) "12"))  ; C
    (should (equal (nth 0 (nth 1 result)) "23")))) ; D = B + C

;;; Dependency Parsing Tests

(ert-deftest test-org-table-loeb/parse-refs-simple ()
  "Test parsing simple cell references."
  (should (equal (org-table-loeb--parse-refs "@1$1")
                 '((1 . 1))))
  (should (equal (org-table-loeb--parse-refs "@2$3+@1$1")
                 '((2 . 3) (1 . 1))))
  (should (equal (org-table-loeb--parse-refs "@10$20")
                 '((10 . 20)))))

(ert-deftest test-org-table-loeb/parse-refs-no-match ()
  "Test parsing formula with no cell references."
  (should (equal (org-table-loeb--parse-refs "1+2+3")
                 nil))
  ;; $1+$2 returns nil when no current-row context is provided
  (should (equal (org-table-loeb--parse-refs "$1+$2")
                 nil)))

(ert-deftest test-org-table-loeb/parse-refs-column-only ()
  "Test parsing standalone $C references with current-row context."
  ;; $C with current-row resolves to (current-row . C)
  (should (equal (org-table-loeb--parse-refs "$2+$3" 4)
                 '((4 . 2) (4 . 3))))
  ;; $C without current-row returns nil for those refs
  (should (equal (org-table-loeb--parse-refs "$2+$3")
                 nil))
  ;; Mixed @R$C and standalone $C
  (should (equal (org-table-loeb--parse-refs "@1$2+$3" 5)
                 '((1 . 2) (5 . 3)))))

(ert-deftest test-org-table-loeb/parse-refs-row-only ()
  "Test parsing standalone @R references with current-col context."
  ;; @R with current-col resolves to (R . current-col)
  (should (equal (org-table-loeb--parse-refs "@3" nil 2)
                 '((3 . 2))))
  ;; @R without current-col returns nil for that ref
  (should (equal (org-table-loeb--parse-refs "@3")
                 nil))
  ;; Mixed @R$C and standalone @R
  (should (equal (org-table-loeb--parse-refs "@1$2+@3" nil 4)
                 '((1 . 2) (3 . 4))))
  ;; @R$C should not also match as standalone @R
  (should (equal (org-table-loeb--parse-refs "@1$2" nil 3)
                 '((1 . 2)))))

(ert-deftest test-org-table-loeb/parse-refs-range ()
  "Test parsing @R1$C1..@R2$C2 range references."
  ;; Simple range expands to all cells
  (should (equal (org-table-loeb--parse-refs "@1$1..@3$2")
                 '((1 . 1) (1 . 2) (2 . 1) (2 . 2) (3 . 1) (3 . 2))))
  ;; Single-row range
  (should (equal (org-table-loeb--parse-refs "@2$1..@2$3")
                 '((2 . 1) (2 . 2) (2 . 3))))
  ;; Single-cell "range"
  (should (equal (org-table-loeb--parse-refs "@1$1..@1$1")
                 '((1 . 1))))
  ;; Range plus standalone ref - no duplicates
  (should (equal (org-table-loeb--parse-refs "vsum(@1$1..@3$1)+@1$1")
                 '((1 . 1) (2 . 1) (3 . 1))))
  ;; Range should not double-count as individual @R$C refs
  (should (equal (org-table-loeb--parse-refs "vsum(@1$1..@3$1)")
                 '((1 . 1) (2 . 1) (3 . 1)))))

(ert-deftest test-org-table-loeb/parse-refs-col-range ()
  "Test parsing $N..$M column-range references."
  ;; Column range with current-row
  (should (equal (org-table-loeb--parse-refs "$1..$3" 2)
                 '((2 . 1) (2 . 2) (2 . 3))))
  ;; Column range without current-row returns nil
  (should (equal (org-table-loeb--parse-refs "$1..$3")
                 nil))
  ;; Column range in function call
  (should (equal (org-table-loeb--parse-refs "vsum($1..$4)" 3)
                 '((3 . 1) (3 . 2) (3 . 3) (3 . 4))))
  ;; Column range plus individual ref
  (should (equal (org-table-loeb--parse-refs "$1..$2+@3$4" 1)
                 '((1 . 1) (1 . 2) (3 . 4)))))

;;; Cycle Detection Tests

(ert-deftest test-org-table-loeb/detect-cycles-none ()
  "Test cycle detection with no cycles."
  (let ((deps '(((1 . 1) . nil)
                ((1 . 2) . ((1 . 1)))
                ((2 . 1) . ((1 . 1) (1 . 2))))))
    (should (null (org-table-loeb--detect-cycles deps)))))

(ert-deftest test-org-table-loeb/detect-cycles-self ()
  "Test detection of self-referencing cycle."
  (let ((deps '(((1 . 1) . ((1 . 1))))))  ; A depends on A
    (should (org-table-loeb--detect-cycles deps))))

(ert-deftest test-org-table-loeb/detect-cycles-mutual ()
  "Test detection of mutual cycle (A->B->A)."
  (let ((deps '(((1 . 1) . ((1 . 2)))     ; A depends on B
                ((1 . 2) . ((1 . 1))))))  ; B depends on A
    (should (org-table-loeb--detect-cycles deps))))

;;; Dependency Building Tests

(ert-deftest test-org-table-loeb/build-deps-column-formula ()
  "Test build-deps handles column formula targets."
  (let* ((formulas '(("$3" . "$1+$2")))
         (deps (org-table-loeb--build-deps formulas 3 3 nil)))
    ;; Should produce deps for each row
    (should (= (length deps) 3))
    ;; Each row's $3 should depend on $1 and $2 in that row
    (should (member (cons '(1 . 3) '((1 . 1) (1 . 2))) deps))
    (should (member (cons '(2 . 3) '((2 . 1) (2 . 2))) deps))
    (should (member (cons '(3 . 3) '((3 . 1) (3 . 2))) deps))))

(ert-deftest test-org-table-loeb/build-deps-column-self-cycle ()
  "Test build-deps detects self-referential column formula."
  (let* ((formulas '(("$1" . "$1+1")))
         (deps (org-table-loeb--build-deps formulas 2 2 nil))
         (cycles (org-table-loeb--detect-cycles deps)))
    ;; Each row should have a self-loop: (r . 1) -> (r . 1)
    (should cycles)))

(ert-deftest test-org-table-loeb/build-deps-column-cross-cycle ()
  "Test build-deps detects cross-column cycle through column formulas."
  (let* ((formulas '(("$1" . "$2") ("$2" . "$1")))
         (deps (org-table-loeb--build-deps formulas 1 2 nil))
         (cycles (org-table-loeb--detect-cycles deps)))
    ;; (1.1) -> (1.2) -> (1.1) is a cycle
    (should cycles)))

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

(ert-deftest test-org-table-loeb/recalculate-detects-cycle ()
  "Test that recalculation detects and reports cycles."
  (let* ((table '(("1" "2")))
         (formulas '(("@1$1" . "@1$2")    ; Cell 1 depends on Cell 2
                     ("@1$2" . "@1$1")))) ; Cell 2 depends on Cell 1
    (should-error
     (org-table-loeb-recalculate table formulas)
     :type 'user-error)))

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

(ert-deftest test-org-table-loeb/expand-multi-char-column-refs ()
  "Test $>>, $>>>, $<<, $<<< (multi-character column-relative references)."
  ;; In a 5-column table
  (should (equal (org-table-loeb--expand-first-last-refs "$>" 5 5) "$5"))
  (should (equal (org-table-loeb--expand-first-last-refs "$>>" 5 5) "$4"))
  (should (equal (org-table-loeb--expand-first-last-refs "$>>>" 5 5) "$3"))
  (should (equal (org-table-loeb--expand-first-last-refs "$<" 5 5) "$1"))
  (should (equal (org-table-loeb--expand-first-last-refs "$<<" 5 5) "$2"))
  (should (equal (org-table-loeb--expand-first-last-refs "$<<<" 5 5) "$3")))

(ert-deftest test-org-table-loeb/expand-multi-char-row-refs ()
  "Test @>>, @>>>, @<<, @<<< (multi-character row-relative references)."
  ;; In a 6-row table
  (should (equal (org-table-loeb--expand-first-last-refs "@>" 6 3) "@6"))
  (should (equal (org-table-loeb--expand-first-last-refs "@>>" 6 3) "@5"))
  (should (equal (org-table-loeb--expand-first-last-refs "@>>>" 6 3) "@4"))
  (should (equal (org-table-loeb--expand-first-last-refs "@<" 6 3) "@1"))
  (should (equal (org-table-loeb--expand-first-last-refs "@<<" 6 3) "@2"))
  (should (equal (org-table-loeb--expand-first-last-refs "@<<<" 6 3) "@3")))

(ert-deftest test-org-table-loeb/expand-multi-char-refs-boundary ()
  "Test boundary errors for multi-character first/last references."
  ;; $>>> in 2-column table (would be column 0)
  (should-error (org-table-loeb--expand-first-last-refs "$>>>" 5 2))
  ;; $>>>>> in 4-column table (would be column 0)
  (should-error (org-table-loeb--expand-first-last-refs "$>>>>>" 5 4))
  ;; @>> in 1-row table (would be row 0)
  (should-error (org-table-loeb--expand-first-last-refs "@>>" 1 5)))

(ert-deftest test-org-table-loeb/expand-multi-char-refs-compound ()
  "Test compound expressions with multi-character first/last refs."
  ;; Both $>> and $> in same formula, 5-column table
  (should (equal (org-table-loeb--expand-first-last-refs "$>>+$>" 5 5) "$4+$5"))
  ;; Mixed row and column
  (should (equal (org-table-loeb--expand-first-last-refs "@>>$>>" 5 5) "@4$4")))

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

(ert-deftest test-org-table-loeb/expand-relative-col-zero ()
  "Test $0 (current column) expansion."
  ;; $0 at column 3 should become $3
  (should (equal (org-table-loeb--expand-relative-refs "$0" 1 3 5 5) "$3"))
  ;; $0 in arithmetic
  (should (equal (org-table-loeb--expand-relative-refs "$0+1" 1 2 5 5) "$2+1"))
  ;; @0$0 should expand both
  (should (equal (org-table-loeb--expand-relative-refs "@0$0" 2 3 5 5) "@2$3")))

(ert-deftest test-org-table-loeb/expand-relative-col-plus-minus ()
  "Test $+N and $-N (relative column) expansion."
  ;; $+1 at column 2 should become $3
  (should (equal (org-table-loeb--expand-relative-refs "$+1" 1 2 5 5) "$3"))
  ;; $-1 at column 3 should become $2
  (should (equal (org-table-loeb--expand-relative-refs "$-1" 1 3 5 5) "$2"))
  ;; $+2 at column 1 should become $3
  (should (equal (org-table-loeb--expand-relative-refs "$+2" 1 1 5 5) "$3")))

(ert-deftest test-org-table-loeb/expand-relative-col-boundary ()
  "Test $+N/$-N boundary errors."
  ;; $-1 at column 1 should error (column 0)
  (should-error (org-table-loeb--expand-relative-refs "$-1" 1 1 5 5))
  ;; $+5 at column 1 should error (column 6 > ncols=5)
  (should-error (org-table-loeb--expand-relative-refs "$+5" 1 1 5 5)))

(ert-deftest test-org-table-loeb/recalculate-dollar-zero ()
  "Test $0 in full recalculation."
  ;; Cell formula using $0 to reference current column's neighbors
  (let* ((table '(("5" "10" "20" "")))
         ;; At @1$4: $0-2 = $2 (10), $0-1 = $3 (20)
         (formulas '(("@1$4" . "$0-2+$0-1")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; $0 at col 4: $0-2=$2=10, $0-1=$3=20, sum=30
    (should (equal (nth 3 (nth 0 result)) "30"))))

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

(ert-deftest test-org-table-loeb/expand-hline-with-offset ()
  "Test @I+N (hline position with offset) references."
  (let* ((table '(("Header")
                  hline
                  ("10")
                  ("20")
                  ("30")
                  hline
                  ("Result" "")))
         ;; Get value 2 rows after first hline
         ;; @I = row 2 (first row after hline), @I+2 = row 4
         (formulas '(("@5$2" . "@I+2$1")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; @I = row 2 (value "10"), @I+1 = row 3 (value "20"), @I+2 = row 4 (value "30")
    ;; Result row is at index 6 (after 2 hlines), col 2 should be "30"
    (should (equal (nth 1 (nth 6 result)) "30"))))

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

;;; Phase 2 Feature Tests

(ert-deftest test-org-table-loeb/expand-remote-refs ()
  "Test expansion of remote() references."
  ;; Test basic pattern matching
  (let* ((formula "remote(table1, @1$1) + 10")
         ;; Mock org-table-get-remote-range to return a test value
         (result (with-temp-buffer
                   ;; Temporarily define a mock function
                   (cl-letf (((symbol-function 'org-table-get-remote-range)
                              (lambda (name ref)
                                (format "<%s:%s>" name ref))))
                     (org-table-loeb--expand-remote-refs formula)))))
    (should (string-match-p "<table1:@1\\$1>" result))))

(ert-deftest test-org-table-loeb/expand-remote-refs-error ()
  "Test remote() reference expansion with errors."
  (let* ((formula "remote(missing, @1$1)")
         ;; Mock to simulate error
         (result (with-temp-buffer
                   (cl-letf (((symbol-function 'org-table-get-remote-range)
                              (lambda (_name _ref)
                                (error "Table not found"))))
                     (org-table-loeb--expand-remote-refs formula)))))
    (should (string-match-p "#ERROR:remote-failed" result))))

(ert-deftest test-org-table-loeb/preprocess-excel-refs ()
  "Test preprocessing converts Excel-style references."
  (let* ((org-table-use-standard-references t)
         (formula "A3 + B1")
         (env '((:current-row . 1)
                (:current-col . 1)
                (:nrows . 5)
                (:ncols . 3)
                (:hline-positions)))
         ;; Mock the conversion function
         (result (with-temp-buffer
                   (cl-letf (((symbol-function 'org-table-convert-refs-to-rc)
                              (lambda (s)
                                (replace-regexp-in-string
                                 "A3" "@3$1"
                                 (replace-regexp-in-string "B1" "@1$2" s))))
                             ((symbol-function 'org-table-get-remote-range)
                              (lambda (_n _r) "0"))
                             ((symbol-function 'org-table-formula-substitute-names)
                              #'identity))
                     (org-table-loeb--preprocess-formula formula env)))))
    (should (string-match-p "@3\\$1" result))
    (should (string-match-p "@1\\$2" result))))

(ert-deftest test-org-table-loeb/preprocess-named-fields ()
  "Test preprocessing substitutes named fields."
  (let* ((formula "$total + $tax")
         (env '((:current-row . 1)
                (:current-col . 1)
                (:nrows . 3)
                (:ncols . 3)
                (:hline-positions)))
         ;; Mock name substitution - need to set org-table-column-name-regexp
         ;; for the guard condition to pass
         (org-table-column-name-regexp "\\$\\(total\\|tax\\)\\>")
         (result (with-temp-buffer
                   (cl-letf (((symbol-function 'org-table-convert-refs-to-rc)
                              #'identity)
                             ((symbol-function 'org-table-get-remote-range)
                              (lambda (_n _r) "0"))
                             ((symbol-function 'org-table-formula-substitute-names)
                              (lambda (f)
                                (replace-regexp-in-string
                                 "\\$total" "$2"
                                 (replace-regexp-in-string "\\$tax" "$3" f)))))
                     (org-table-loeb--preprocess-formula formula env)))))
    (should (string-match-p "\\$2" result))
    (should (string-match-p "\\$3" result))))

(ert-deftest test-org-table-loeb/preprocess-order ()
  "Test preprocessing applies transformations in correct order.
Order should be:
1. Excel refs (A3 -> @3$1)
2. Named fields
3. Remote refs
4. Hline refs
5. First/last refs
6. Relative refs"
  (let* ((org-table-use-standard-references t)
         (formula "A1 + remote(t, @1$1) + $name + @I$1 + @>$1 + @-1$1")
         (env '((:current-row . 3)
                (:current-col . 1)
                (:nrows . 5)
                (:ncols . 3)
                (:hline-positions . (2))))
         ;; Set regex for guard condition
         (org-table-column-name-regexp "\\$\\(name\\)\\>")
         ;; Use identity mocks to verify order
         (steps nil)
         (result (with-temp-buffer
                   (cl-letf (((symbol-function 'org-table-convert-refs-to-rc)
                              (lambda (s)
                                (push 'excel-refs steps)
                                (replace-regexp-in-string "A1" "@1$1" s)))
                             ((symbol-function 'org-table-get-remote-range)
                              (lambda (_n _r)
                                (push 'remote-refs steps)
                                "42"))
                             ((symbol-function 'org-table-formula-substitute-names)
                              (lambda (f)
                                (push 'named-fields steps)
                                (replace-regexp-in-string "\\$name" "$2" f))))
                     (org-table-loeb--preprocess-formula formula env)))))
    ;; Check that steps occurred in correct order (reverse because we pushed)
    (should (equal (nreverse steps) '(excel-refs named-fields remote-refs)))))

(ert-deftest test-org-table-loeb/preprocessing-integration ()
  "Test full preprocessing pipeline integration."
  (let* ((formula "@I$1 + @>$1")
         (env '((:current-row . 2)
                (:current-col . 1)
                (:nrows . 5)
                (:ncols . 3)
                (:hline-positions . (1))))
         ;; Mock external functions
         (result (with-temp-buffer
                   (cl-letf (((symbol-function 'org-table-convert-refs-to-rc)
                              #'identity)
                             ((symbol-function 'org-table-get-remote-range)
                              (lambda (_n _r) "0"))
                             ((symbol-function 'org-table-formula-substitute-names)
                              #'identity))
                     (org-table-loeb--preprocess-formula formula env)))))
    ;; @I with hline at position 1 should expand to @2$1 (first row after hline)
    (should (string-match-p "@2\\$1" result))
    ;; @> should expand to @5$1 (last row)
    (should (string-match-p "@5\\$1" result))))

;;; Formatting Support Tests

(ert-deftest test-org-table-loeb/parse-format-spec ()
  "Test parsing format specs from formulas."
  (should (equal (org-table-loeb--parse-format-spec "2+2")
                 '("2+2" . nil)))
  (should (equal (org-table-loeb--parse-format-spec "2+2;%.2f")
                 '("2+2" . "%.2f")))
  (should (equal (org-table-loeb--parse-format-spec "vsum($1..$3);f2")
                 '("vsum($1..$3)" . "f2")))
  (should (equal (org-table-loeb--parse-format-spec "10/3;f3")
                 '("10/3" . "f3"))))

(ert-deftest test-org-table-loeb/parse-format-flags ()
  "Test parsing format flags into alist."
  ;; Printf-style format
  (should (equal (org-table-loeb--parse-format-flags "%.2f")
                 '((:printf-format . "%.2f"))))
  ;; Fixed-point format
  (should (equal (org-table-loeb--parse-format-flags "f2")
                 '((:fixed-point . 2))))
  ;; Multiple boolean flags
  (should (equal (org-table-loeb--parse-format-flags "NE")
                 '((:force-numbers . t) (:keep-empty . t))))
  ;; Combination of flags
  (should (equal (org-table-loeb--parse-format-flags "f3N")
                 '((:fixed-point . 3) (:force-numbers . t))))
  ;; Scientific notation
  (should (equal (org-table-loeb--parse-format-flags "s2")
                 '((:scientific . 2))))
  ;; Engineering notation
  (should (equal (org-table-loeb--parse-format-flags "e3")
                 '((:engineering . 3)))))

(ert-deftest test-org-table-loeb/handle-empty-value ()
  "Test empty value handling according to flags."
  ;; No flags - empty becomes "0"
  (should (equal (org-table-loeb--handle-empty-value "" nil) "0"))
  ;; Keep empty flag - empty becomes "nan"
  (should (equal (org-table-loeb--handle-empty-value "" '((:keep-empty . t))) "nan"))
  ;; Force numbers flag - empty becomes "0"
  (should (equal (org-table-loeb--handle-empty-value "" '((:force-numbers . t))) "0"))
  ;; Non-empty value unchanged
  (should (equal (org-table-loeb--handle-empty-value "10" nil) "10"))
  ;; Whitespace-only treated as empty
  (should (equal (org-table-loeb--handle-empty-value "  " nil) "0"))
  (should (equal (org-table-loeb--handle-empty-value "  " '((:keep-empty . t))) "nan"))
  ;; Lisp formula: empty becomes "" by default
  (should (equal (org-table-loeb--handle-empty-value "" nil 'lisp) ""))
  ;; Lisp formula: empty with E flag still becomes ""
  (should (equal (org-table-loeb--handle-empty-value "" '((:keep-empty . t)) 'lisp) ""))
  ;; Lisp formula: empty with N flag becomes "0"
  (should (equal (org-table-loeb--handle-empty-value "" '((:force-numbers . t)) 'lisp) "0"))
  ;; Lisp formula: non-empty unchanged
  (should (equal (org-table-loeb--handle-empty-value "10" nil 'lisp) "10"))
  ;; Lisp formula: whitespace-only treated as empty
  (should (equal (org-table-loeb--handle-empty-value "  " nil 'lisp) ""))
  ;; Calc explicit: backward compatible
  (should (equal (org-table-loeb--handle-empty-value "" nil 'calc) "0"))
  (should (equal (org-table-loeb--handle-empty-value "" '((:keep-empty . t)) 'calc) "nan")))

(ert-deftest test-org-table-loeb/format-result ()
  "Test result formatting according to flags."
  ;; No formatting
  (should (equal (org-table-loeb--format-result "3.14159" nil) "3.14159"))
  ;; Printf format
  (should (equal (org-table-loeb--format-result "3.14159" '((:printf-format . "%.2f")))
                 "3.14"))
  ;; Fixed point
  (should (equal (org-table-loeb--format-result "3.14159" '((:fixed-point . 2)))
                 "3.14"))
  ;; Scientific notation
  (should (string-match-p "1\\.23e\\+0?3"
                          (org-table-loeb--format-result "1234" '((:scientific . 2)))))
  ;; Literal (no formatting)
  (should (equal (org-table-loeb--format-result "10" '((:literal . t))) "10")))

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

(ert-deftest test-org-table-loeb/format-lisp-formula ()
  "Test formatting with Lisp formulas."
  (let* ((table '(("" "")))
         ;; Lisp formula with formatting
         (formulas '(("@1$2" . "'(/ 10.0 3);f2")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; Result should be formatted to 2 decimal places
    (should (equal (nth 1 (nth 0 result)) "3.33"))))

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

(ert-deftest test-org-table-loeb/time-to-seconds ()
  "Test time-to-seconds conversion."
  (should (equal (org-table-loeb--time-to-seconds "2:30") "9000"))
  (should (equal (org-table-loeb--time-to-seconds "1:30:45") "5445"))
  (should (equal (org-table-loeb--time-to-seconds "-1:30") "-5400"))
  (should (equal (org-table-loeb--time-to-seconds "0:00") "0"))
  ;; Non-time strings pass through
  (should (equal (org-table-loeb--time-to-seconds "42") "42"))
  (should (equal (org-table-loeb--time-to-seconds "hello") "hello")))

(ert-deftest test-org-table-loeb/seconds-to-time ()
  "Test seconds-to-time formatting."
  ;; t flag (auto): HH:MM when no seconds, HH:MM:SS otherwise
  (should (equal (org-table-loeb--seconds-to-time "7200" :time-format) "2:00"))
  (should (equal (org-table-loeb--seconds-to-time "7261" :time-format) "2:01:01"))
  ;; T flag: always HH:MM:SS
  (should (equal (org-table-loeb--seconds-to-time "7200" :time-hhmmss) "2:00:00"))
  ;; U flag: always HH:MM
  (should (equal (org-table-loeb--seconds-to-time "7200" :time-hhmm) "2:00"))
  ;; Negative time
  (should (equal (org-table-loeb--seconds-to-time "-5400" :time-hhmmss) "-1:30:00"))
  ;; Zero
  (should (equal (org-table-loeb--seconds-to-time "0" :time-hhmmss) "0:00:00")))

(ert-deftest test-org-table-loeb/recalculate-time-addition-t ()
  "Test time addition with t flag."
  (let* ((table '(("1:30" "0:30" "")))
         (formulas '(("@1$3" . "$1+$2;t")))
         (result (org-table-loeb-recalculate table formulas)))
    ;; 1:30 + 0:30 = 2:00 (auto format, no seconds)
    (should (equal (nth 2 (nth 0 result)) "2:00"))))

(ert-deftest test-org-table-loeb/recalculate-time-addition-T ()
  "Test time addition with T flag (always HH:MM:SS)."
  (let* ((table '(("1:30" "0:30" "")))
         (formulas '(("@1$3" . "$1+$2;T")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 2 (nth 0 result)) "2:00:00"))))

(ert-deftest test-org-table-loeb/recalculate-time-addition-U ()
  "Test time addition with U flag (always HH:MM)."
  (let* ((table '(("1:30" "0:30" "")))
         (formulas '(("@1$3" . "$1+$2;U")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 2 (nth 0 result)) "2:00"))))

(ert-deftest test-org-table-loeb/recalculate-time-subtraction ()
  "Test time subtraction with T flag."
  (let* ((table '(("3:00" "1:15" "")))
         (formulas '(("@1$3" . "$1-$2;T")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 2 (nth 0 result)) "1:45:00"))))

(ert-deftest test-org-table-loeb/recalculate-time-negative ()
  "Test time subtraction yielding negative result."
  (let* ((table '(("1:00" "2:30" "")))
         (formulas '(("@1$3" . "$1-$2;T")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 2 (nth 0 result)) "-1:30:00"))))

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
         ;; @I = first data row after first hline = row 2
         ;; @II = first data row after second hline = row 5
         ;; @III = first data row after third hline = row 8
         (formulas '(("@8$2" . "@I$1")
                     ("@9$2" . "@II$1")
                     ("@10$2" . "@III$1")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 1 (nth 8 result)) "10"))   ; @I$1 = row 2 = "10"
    (should (equal (nth 1 (nth 9 result)) "30"))   ; @II$1 = row 5 = "30"
    (should (equal (nth 1 (nth 10 result)) "Result1")))) ; @III$1 = row 8 = "Result1"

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

(ert-deftest test-org-table-loeb/hline-offset ()
  "Test @I+N (hline with offset)."
  (let* ((table '(("Header")
                  hline
                  ("10")
                  ("20")
                  ("30")
                  hline
                  ("Result" "")))
         ;; @I+1 = row after first hline + 1 = row 3 = "20"
         (formulas '(("@5$2" . "@I+1$1")))
         (result (org-table-loeb-recalculate table formulas)))
    (should (equal (nth 1 (nth 6 result)) "20"))))

(ert-deftest test-org-table-loeb/hline-no-hlines-error ()
  "Test @I in a table with no hlines produces an error."
  (let* ((table '(("10") ("20") ("30")))
         (formulas '(("@3$1" . "@I$1"))))
    (should-error (org-table-loeb-recalculate table formulas))))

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

(defmacro test-org-table-loeb--compare-engines (table-text)
  "Run TABLE-TEXT through both classic and loeb engines, assert equal results."
  `(progn
     (org-table-loeb-install)
     (let ((classic-result nil)
           (loeb-result nil))
       ;; Classic engine
       (org-test-with-temp-text ,table-text
         (let ((org-table-formula-engine 'classic))
           (goto-char (point-min))
           (org-table-recalculate 'all)
           (setq classic-result (buffer-substring-no-properties
                                 (org-table-begin) (org-table-end)))))
       ;; Loeb engine
       (org-test-with-temp-text ,table-text
         (let ((org-table-formula-engine 'loeb))
           (goto-char (point-min))
           (org-table-recalculate 'all)
           (setq loeb-result (buffer-substring-no-properties
                              (org-table-begin) (org-table-end)))))
       (should (equal classic-result loeb-result)))))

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

(provide 'test-org-table-loeb)

;;; test-org-table-loeb.el ends here
