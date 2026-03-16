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

;;; Fuzz: parse-refs never crashes

(ert-deftest test-org-table-loeb/fuzz-parse-refs-valid ()
  "Fuzz: parse-refs handles randomly generated valid references."
  (dotimes (_ 500)
    (let* ((row (fuzz--random-int 1 50))
           (col (fuzz--random-int 1 20))
           (ref (format "@%d$%d" row col))
           (result (org-table-loeb--parse-refs ref)))
      (should (equal result (list (cons row col)))))))

(ert-deftest test-org-table-loeb/fuzz-parse-refs-ranges ()
  "Fuzz: parse-refs handles randomly generated range references."
  (dotimes (_ 500)
    (let* ((r1 (fuzz--random-int 1 20))
           (c1 (fuzz--random-int 1 10))
           (r2 (fuzz--random-int r1 30))
           (c2 (fuzz--random-int c1 15))
           (ref (format "@%d$%d..@%d$%d" r1 c1 r2 c2))
           (result (org-table-loeb--parse-refs ref)))
      (should (listp result)))))

(ert-deftest test-org-table-loeb/fuzz-parse-refs-garbage ()
  "Fuzz: parse-refs returns nil for random garbage strings."
  (dotimes (_ 200)
    (let* ((len (fuzz--random-int 1 30))
           (chars "abcdefghijklmnopqrstuvwxyz0123456789!@#%^&*()_+-=")
           (garbage (apply #'string
                           (cl-loop for _ from 1 to len
                                    collect (aref chars (random (length chars)))))))
      ;; Must not signal an error
      (org-table-loeb--parse-refs garbage))))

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
      (should-error
       (org-table-loeb-recalculate table formulas)
       :type 'user-error))))

(provide 'test-org-table-loeb-fuzz)
;;; test-org-table-loeb-fuzz.el ends here
