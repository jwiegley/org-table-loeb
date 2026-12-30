;;; test-org-table-loeb-parity.el --- Parity with the classic engine  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Free Software Foundation, Inc.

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

;; Tests comparing the loeb engine with the classic engine, one per
;; item of docs/parity/feature-inventory.md, plus tests for remote
;; references across files and for constants.el.

;;; Code:

(require 'org-table-loeb)
(require 'org-test)
(require 'org)
(require 'org-id)
(require 'test-org-table-loeb)

(defconst test-org-table-loeb-parity--directory
  (file-name-directory (or load-file-name buffer-file-name))
  "Directory of this file.")

(defun test-org-table-loeb-parity--strict (text &optional all)
  "Assert that both engines agree on TEXT, pass for pass.
The loeb engine reads old values for forward references, so that it
must reproduce a pass of the classic engine exactly.  ALL is as in
`test-org-table-loeb--compare-engines'."
  (let ((org-table-loeb-resolve-forward-references nil))
    (test-org-table-loeb--compare-engines text all)))

(defun test-org-table-loeb-parity--both (text &optional all)
  "Assert that both engines agree on TEXT in both loeb settings.
Use this for tables without forward references.  ALL is as in
`test-org-table-loeb--compare-engines'."
  (test-org-table-loeb-parity--strict text all)
  (let ((org-table-loeb-resolve-forward-references t))
    (test-org-table-loeb--compare-engines text all)))

(defun test-org-table-loeb-parity--loeb (text &optional all)
  "Return the buffer text after the loeb engine recalculated TEXT.
ALL is the argument for `org-table-recalculate', default `all'."
  (car (test-org-table-loeb--run-engine text 'loeb (or all 'all))))

;;; Remote references across files and through IDs

(defmacro test-org-table-loeb-parity--with-files (specs &rest body)
  "Execute BODY with temporary Org files.
SPECS is a list of (VARIABLE CONTENTS).  Each VARIABLE is bound to
the name of a file with these CONTENTS.  The ID locations of the
files are known while BODY runs."
  (declare (indent 1))
  `(let* ((dir (make-temp-file "org-table-loeb" t))
          (org-id-locations-file (expand-file-name "ids" dir))
          (org-id-locations nil)
          (org-id-files nil)
          (org-id-extra-files nil)
          (org-agenda-files nil)
          (org-id-track-globally t)
          (inhibit-message t)
          ,@(mapcar (lambda (spec)
                      `(,(car spec)
                        (expand-file-name ,(format "%s.org" (car spec)) dir)))
                    specs))
     (unwind-protect
         (progn
           ,@(mapcar (lambda (spec)
                       `(with-temp-file ,(car spec) (insert ,(cadr spec))))
                     specs)
           (org-id-update-id-locations (list ,@(mapcar #'car specs)) t)
           ,@body)
       (dolist (file (list ,@(mapcar #'car specs)))
         (let ((buffer (get-file-buffer file)))
           (when buffer
             (with-current-buffer buffer (set-buffer-modified-p nil))
             (kill-buffer buffer))))
       (delete-directory dir t))))

(defun test-org-table-loeb-parity--file-outcome (file engine &optional all)
  "Recalculate the last table of FILE with ENGINE.
Return the buffer text and the error signaled.  The file is not
saved.  ALL is the argument for `org-table-recalculate'."
  (org-table-loeb-install)
  (let ((buffer (find-file-noselect file))
        (org-table-formula-engine engine)
        failure)
    (unwind-protect
        (with-current-buffer buffer
          (goto-char (point-max))
          (while (not (org-at-table-p)) (forward-line -1))
          (condition-case err
              (org-table-recalculate (or all 'all))
            (error (setq failure err)))
          (list (buffer-substring-no-properties (point-min) (point-max))
                failure))
      (with-current-buffer buffer (set-buffer-modified-p nil))
      (kill-buffer buffer))))

(defun test-org-table-loeb-parity--file-compare (file &optional all)
  "Assert both engines agree on the last table of FILE; return the text.
ALL is the argument for `org-table-recalculate'."
  (let ((classic (test-org-table-loeb-parity--file-outcome file 'classic all))
        (loeb (test-org-table-loeb-parity--file-outcome file 'loeb all)))
    (should (equal classic loeb))
    (car loeb)))

(defconst test-org-table-loeb-parity--source "* Rates
:PROPERTIES:
:ID:       9f1c2a4e-loeb-rates
:END:

Some text before the table.

| ! | item   | rate |  dur |
|---+--------+------+------|
|   | apple  |  1.5 | 1:30 |
|   | pear   |    2 | 0:45 |
|   | quince |      | 2:00 |
| ^ |        | last |      |

* Other
:PROPERTIES:
:ID:       9f1c2a4e-loeb-other
:END:

#+NAME: named
| 7 | 8 |
| 9 |   |
"
  "Contents of a file with tables that other files refer to.")

(ert-deftest test-org-table-loeb-parity/remote-id-other-file ()
  "A remote reference by ID to a table in another file."
  (test-org-table-loeb-parity--with-files
   ((source test-org-table-loeb-parity--source)
    (target "| a |   |   |
| b |   |   |
#+TBLFM: $2=remote(9f1c2a4e-loeb-rates, @2$3)*2::@1$3=vsum(remote(9f1c2a4e-loeb-rates, @2$3..@>>$3))::@2$3=remote(9f1c2a4e-loeb-other, @1$1)+remote(9f1c2a4e-loeb-other, @>$1)
"))
   (should (equal (test-org-table-loeb-parity--file-compare target)
                  "| a | 3. | 3.5 |
| b | 3. |  16 |
#+TBLFM: $2=remote(9f1c2a4e-loeb-rates, @2$3)*2::@1$3=vsum(remote(9f1c2a4e-loeb-rates, @2$3..@>>$3))::@2$3=remote(9f1c2a4e-loeb-other, @1$1)+remote(9f1c2a4e-loeb-other, @>$1)
"))))

(ert-deftest test-org-table-loeb-parity/remote-id-names-and-modes ()
  "Remote names, durations and mode flags across files."
  (test-org-table-loeb-parity--with-files
   ((source test-org-table-loeb-parity--source)
    (target "|   |   |   |   |   |
#+TBLFM: @1$1=remote(9f1c2a4e-loeb-rates, $last)::@1$2=vsum(remote(9f1c2a4e-loeb-rates, @I$dur..@II$dur));T::@1$3=vmean(remote(9f1c2a4e-loeb-rates, @2$rate..@4$rate));EN::@1$4='(concat remote(9f1c2a4e-loeb-rates, @2$item..@4$item))::@1$5='(length '(remote(9f1c2a4e-loeb-rates, @2$3..@4$3)));E
"))
   (let ((text (test-org-table-loeb-parity--file-compare target)))
     (should (string-match-p "04:15:00" text))
     (should (string-match-p "applepearquince" text)))))

(ert-deftest test-org-table-loeb-parity/remote-id-same-file ()
  "A remote reference by ID to a table in the same file."
  (test-org-table-loeb-parity--with-files
   ((target (concat test-org-table-loeb-parity--source "
* Sum
|   |   |
#+TBLFM: @1$1=vsum(remote(9f1c2a4e-loeb-rates, @2$3..@3$3))::@1$2=remote(named, @1$2)
")))
   (should (string-match-p
            "| 3\\.5 | 8 |"
            (test-org-table-loeb-parity--file-compare target)))))

(ert-deftest test-org-table-loeb-parity/remote-indirect-id ()
  "The ID of the remote table is read from a field."
  (test-org-table-loeb-parity--with-files
   ((source test-org-table-loeb-parity--source)
    (target "| 9f1c2a4e-loeb-rates |   |
| 9f1c2a4e-loeb-other |   |
#+TBLFM: $2=remote($1, @>>$<<)
"))
   (should (string-match-p
            "rates | *quince *|\n| 9f1c2a4e-loeb-other | *8 *|"
            (test-org-table-loeb-parity--file-compare target)))))

(ert-deftest test-org-table-loeb-parity/remote-missing ()
  "An unknown remote table signals the same error."
  (test-org-table-loeb-parity--with-files
   ((target "| 1 |   |\n#+TBLFM: $2=remote(no-such-id, @1$1)\n"))
   (let ((outcome (test-org-table-loeb-parity--file-outcome target 'loeb)))
     (should (eq (car (nth 1 outcome)) 'user-error)))
   (test-org-table-loeb-parity--file-compare target)))

(ert-deftest test-org-table-loeb-parity/remote-looked-up-once ()
  "A remote reference is resolved once per recalculation."
  (let ((text "| 1 |   |\n| 2 |   |\n| 3 |   |
#+TBLFM: $2=$1*remote(src, @1$1)\n\n#+NAME: src\n| 5 |\n")
        (calls 0))
    (cl-letf* ((orig (symbol-function 'org-table-get-remote-range))
               ((symbol-function 'org-table-get-remote-range)
                (lambda (&rest args) (cl-incf calls) (apply orig args))))
      (should (string-match-p "| 3 | 15 |"
                              (test-org-table-loeb-parity--loeb text))))
    (should (= calls 1))))

;;; constants.el

(defmacro test-org-table-loeb-parity--with-constants (&rest body)
  "Execute BODY with constants.el loaded from the fixtures."
  (declare (indent 0))
  `(let ((load-path (cons (expand-file-name
                           "testing/fixtures"
                           test-org-table-loeb-parity--directory)
                          load-path)))
     (require 'constants)
     (defvar constants-unit-system)
     ,@body))

(ert-deftest test-org-table-loeb-parity/constants-el ()
  "Constants and units of constants.el, as in the manual example."
  (test-org-table-loeb-parity--with-constants
   (dolist (system '(SI cgs))
     (let ((constants-unit-system system))
       (dolist (text '("| 1e9 |   |\n| 2.4e9 |   |\n#+TBLFM: $2=$c/$1/$cm"
                       "| 2 |   |   |\n#+TBLFM: $2=$1*$km::$3=$h*$1;s3"
                       "| 3 |   |\n#+TBLFM: $2='(* $1 $kk);N"
                       "| 3 |   |\n#+TBLFM: $2=$1*$nosuchconstant"
                       "| 3 |   |\n#+TBLFM: $2=$1*$Grav/$me;p20 n5"))
         (test-org-table-loeb-parity--both text))))
   (let ((constants-unit-system 'SI))
     (should (equal (test-org-table-loeb-parity--loeb
                     "| 1e9 |   |\n#+TBLFM: $2=$c/$1/$cm")
                    "| 1e9 | 29.979246 |\n#+TBLFM: $2=$c/$1/$cm")))))

(ert-deftest test-org-table-loeb-parity/constants-priority ()
  "Table parameters and Org constants take priority over constants.el."
  (test-org-table-loeb-parity--with-constants
   (let ((org-table-formula-constants '(("c" . "3") ("mine" . "11"))))
     (test-org-table-loeb-parity--both
      "| 2 |   |   |\n#+TBLFM: $2=$1*$c::$3=$1*$mine")
     (test-org-table-loeb-parity--both
      "| $ | c=5 |   |\n| # | 2 |   |\n#+TBLFM: $3=$2*$c")
     (should (string-match-p
              "| 2 | 6 | 22 |"
              (test-org-table-loeb-parity--loeb
               "| 2 |   |   |\n#+TBLFM: $2=$1*$c::$3=$1*$mine"))))))

;;; One test per item of docs/parity/feature-inventory.md

(defmacro test-org-table-loeb-parity--define (id doc &rest cases)
  "Define the parity test for inventory item ID, documented by DOC.
Each of CASES is a table as a string, or a list (TEXT ALL), or
a list (:strict TEXT [ALL]) for a table with forward references,
which is only compared with forward-reference resolution turned off."
  (declare (indent 2) (doc-string 2))
  `(ert-deftest ,(intern (format "test-org-table-loeb-parity/%s" id)) ()
     ,doc
     ,@(mapcar
        (lambda (case)
          (cond
           ((stringp case) `(test-org-table-loeb-parity--both ,case))
           ((eq (car case) :strict)
            `(test-org-table-loeb-parity--strict ,(nth 1 case) ,(nth 2 case)))
           (t `(test-org-table-loeb-parity--both ,(car case) ,(cadr case)))))
        cases)))

(defun test-org-table-loeb-parity--with-engines (text function)
  "Call FUNCTION in a buffer holding TEXT, once per engine.
Point is at the first table.  Return the list of both values, classic
first."
  (mapcar (lambda (engine)
            (org-table-loeb-install)
            (org-test-with-temp-text text
                                     (let ((org-table-formula-engine engine)
                                           (inhibit-message t))
                                       (goto-char (point-min))
                                       (while (and (not (org-at-table-p)) (zerop (forward-line 1))))
                                       (funcall function))))
          '(classic loeb)))

;;;; 1. Field references

(test-org-table-loeb-parity--define R01 "Absolute field references."
                                    "| 1 | 2 |  |\n| 3 | 4 |  |\n#+TBLFM: $3=@1$1+@2$2"
                                    "| 1 | 2 |  |\n| 3 | 4 |  |\n#+TBLFM: @2$3=@1$1*@1$2-@2$1")

(test-org-table-loeb-parity--define R02 "A column alone is in the current row."
                                    "| 1 | 2 |  |\n| 3 | 4 |  |\n#+TBLFM: $3=$1+$2"
                                    "| h | h | h |\n|---+---+---|\n| 1 | 2 |  |\n| 3 | 4 |  |\n#+TBLFM: $3=$1*$2")

(test-org-table-loeb-parity--define R03 "A row alone is in the current column."
                                    "| 1 | 2 |\n| 3 | 4 |\n|   |   |\n#+TBLFM: @3$1=@1+@2::@3$2=@1*@2"
                                    "| 1 | 2 |\n| 3 | 4 |\n|   |   |\n#+TBLFM: @3=@1-@2")

(test-org-table-loeb-parity--define R04 "Relative columns and $0."
                                    "| 1 | 2 |   |\n#+TBLFM: $3=$-2+$-1"
                                    "| 1 | 2 | 3 |\n#+TBLFM: @1$1=$+1+$+2"
                                    "| 4 | 5 |\n#+TBLFM: $2=$0*2"
                                    "| 4 | 5 | 6 |\n#+TBLFM: $2=$-1+$+1+$0")

(test-org-table-loeb-parity--define R05
                                    "A relative column left of the table is column 1."
                                    "| 1 | 2 | 3 |\n#+TBLFM: @1$3=$-7+1"
                                    "| 1 | 2 | 3 |\n#+TBLFM: @1$2='(concat $-2 $-9)")

(test-org-table-loeb-parity--define R06
                                    "A column beyond the line is an invalid field specifier."
                                    "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: $2=$1+$9"
                                    "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: @2$2=$+1"
                                    "| 1 | 2 | 3 |\n| 3 | 4 |\n#+TBLFM: $1=$3")

(test-org-table-loeb-parity--define R07 "Relative rows and @0."
                                    "| 1 |   |\n| 2 |   |\n| 3 |   |\n#+TBLFM: @2$2=@-1$1+@+1$1+@0$1"
                                    "| 1 |   |\n| 2 |   |\n| 3 |   |\n#+TBLFM: @3$2=@-2$1::@1$2=@+2$-1"
                                    "| h |   |\n|---+---|\n| 1 |   |\n| 2 |   |\n| 3 |   |\n#+TBLFM: $2=@-1$1")

(test-org-table-loeb-parity--define R08
                                    "A relative row leaving the table is an error; earlier fields stay."
                                    "| 1 |   |\n| 2 |   |\n| 3 |   |\n#+TBLFM: $2=@-1$1"
                                    "| 1 | 2 |  |\n| 4 | 5 |  |\n#+TBLFM: $3=@+1$1"
                                    "| 1 | 2 |  |\n| 4 | 5 |  |\n#+TBLFM: @2$3=@+1$1::@1$3=5"
                                    "| 1 |   |\n| 2 |   |\n#+TBLFM: $2=vsum(@-3..@0)")

(ert-deftest test-org-table-loeb-parity/R09 ()
  "Relative references and `org-table-relative-ref-may-cross-hline'."
  (dolist (org-table-relative-ref-may-cross-hline '(t nil error))
    (dolist (text '("| h |   |\n|---+---|\n| 1 |   |\n| 2 |   |\n|---+---|\n| 3 |   |\n#+TBLFM: $2=@-1$1"
                    "| h |   |\n|---+---|\n| 1 |   |\n| 2 |   |\n|---+---|\n| 3 |   |\n| 4 |   |\n#+TBLFM: @2$2=@+2$1::@3$2=@+1$1::@4$2=@-2$1"
                    "| 1 |   |\n|---+---|\n| 2 |   |\n| 3 |   |\n#+TBLFM: @2$2=vsum(@-1$1..@+1$1)"))
      (test-org-table-loeb-parity--both text))))

(test-org-table-loeb-parity--define R10 "First and last rows and columns."
                                    "| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n| 7 | 8 |   |\n#+TBLFM: @>$>=@<$<+@>>$>>+@<<$<<<"
                                    "| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n#+TBLFM: @>$1=@<::@<$>=$<+$<<"
                                    "| 1 | 2 | 3 | 4 |\n#+TBLFM: $>=$<<<+$>>>")

(test-org-table-loeb-parity--define R11
                                    "A first/last reference outside the table is an error."
                                    "| 1 | 2 | 3 |\n#+TBLFM: @1$1=$>>>>"
                                    "| 1 | 2 | 3 |\n#+TBLFM: @1$1=@>>$1"
                                    "| 1 | 2 | 3 |\n#+TBLFM: $<<<<=1")

(test-org-table-loeb-parity--define R12 "Absolute hline references."
                                    "| h |   |\n|---+---|\n| 1 |   |\n| 2 |   |\n|---+---|\n| 3 |   |\n#+TBLFM: @>$2=@I$1+@II$1"
                                    "| h |   |\n|---+---|\n| 1 |   |\n| 2 |   |\n|---+---|\n| 3 |   |\n#+TBLFM: @1$2=vsum(@I$1..@II$1)::@>$2=vsum(@I$1..@>$1)")

(test-org-table-loeb-parity--define R13 "Hlines relative to the current line."
                                    "| a | b |\n|---+---|\n| 1 |   |\n| 2 |   |\n|---+---|\n| 3 |   |\n#+TBLFM: $2=@-I$1"
                                    "| a | b |\n|---+---|\n| 1 |   |\n| 2 |   |\n|---+---|\n| 3 |   |\n#+TBLFM: @2$2=@+I$1::@>$2=vsum(@-II..@-I)::@3$2=@-I$1+@+I$1"
                                    "| 1 |   |\n| 2 |   |\n#+TBLFM: $2=@-I$1")

(test-org-table-loeb-parity--define R14 "Data-line offsets from an hline."
                                    "| h |   |\n|---+---|\n| 10 |   |\n| 20 |   |\n| 30 |   |\n|---+---|\n| r |   |\n#+TBLFM: @5$2=@I+2$1::@1$2=@II-1$1::@2$2=@I+1$1"
                                    "| a |   |\n|---+---|\n| b |   |\n|---+---|\n| c |   |\n|---+---|\n| d |   |\n| e |   |\n#+TBLFM: @1$2='(concat @III+2$1 @II+1$1 @-I+1$1)"
                                    "| h |   |\n|---+---|\n| 10 |   |\n| 20 |   |\n#+TBLFM: @3$2=@I-1$1::@2$2=@I+5$1")

(test-org-table-loeb-parity--define R15 "A leading hline is not @I."
                                    "|---+---|\n| h |   |\n|---+---|\n| 1 |   |\n| 2 |   |\n#+TBLFM: @>$2=@I$1"
                                    "|---+---|\n| h |   |\n|---+---|\n| 1 |   |\n| 2 |   |\n|---+---|\n#+TBLFM: @1$2=vsum(@I..@II)")

(test-org-table-loeb-parity--define R16 "The imaginary hline ending the table."
                                    "| h |   |\n|---+---|\n| 1 |   |\n| 2 |   |\n#+TBLFM: @1$2=vsum(@I$1..@II$1)"
                                    "| h |\n|---|\n| 10 |\n| 20 |\n| 30 |\n#+TBLFM: @1$1=@II$1"
                                    "| 10 |\n| 20 |\n| 30 |\n#+TBLFM: @3$1=@I$1"
                                    "| 10 |  |\n| 20 |  |\n#+TBLFM: $2=vsum(@<$1..@+I$1)")

(test-org-table-loeb-parity--define R17 "Field coordinates @# and $#."
                                    "| 1 |   |\n| 2 |   |\n| 3 |   |\n#+TBLFM: $2=@#*10+$#"
                                    "|   |   |\n|   |   |\n|   |   |\n#+TBLFM: @<$<..@>$>=if(@# % 2, $#, string(\"\"))"
                                    "| a |   |\n| b |   |\n#+TBLFM: $2='(format \"%s-%d-%d\" $1 @# $#)"
                                    "| h |   |\n|---+---|\n| a |   |\n| b |   |\n#+TBLFM: $2=@@#$1::@1$2=@#+$#")

(ert-deftest test-org-table-loeb-parity/R18 ()
  "Standard references under `org-table-use-standard-references'."
  (dolist (org-table-use-standard-references '(nil from t))
    (dolist (text '("| 1 | 2 |   |\n| 3 | 4 |   |\n#+TBLFM: $3=A1+B2"
                    "| 1 | 2 |   |\n| 3 | 4 |   |\n#+TBLFM: @2$3=vsum(A1..B2)"
                    "#+NAME: src\n| 1 | 2 |\n| 3 | 4 |\n\n|   |   |\n#+TBLFM: @1$1=remote(src, B2)::@1$2=vsum(remote(src, A1..B2))"))
      (test-org-table-loeb-parity--both text))))

(test-org-table-loeb-parity--define R19 "Old &row references are an error."
                                    "| 1 |   |\n#+TBLFM: $2=$1+&1"
                                    "| 1 |   |\n#+TBLFM: $2='(concat \"a\" \"&-1\")")

(test-org-table-loeb-parity--define R20 "A row beyond the table."
                                    "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: @5$1=1"
                                    "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: @1$1=@9$1"
                                    "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: @1$1=vsum(@1$2..@7$2)")

(test-org-table-loeb-parity--define R21
                                    "A field beyond the end of a short line is empty."
                                    "| 1 | 2 | 3 |\n| 4 | 5 |\n#+TBLFM: @1$1=@2$3+1"
                                    "| 1 | 2 | 3 |\n| 4 | 5 |\n#+TBLFM: @1$1='(concat \"[\" @2$3 \"]\")")

;;;; 2. Range references

(test-org-table-loeb-parity--define G01 "Rectangles, in any corner order."
                                    "| 1 | 2 |   |\n| 3 | 4 |   |\n#+TBLFM: @1$3=vsum(@1$1..@2$2)::@2$3='(concat @2$2..@1$1)"
                                    "| 1 | 2 |   |\n| 3 | 4 |   |\n#+TBLFM: @1$3='(concat @1$2..@2$1)::@2$3='(concat @2$1..@1$2)")

(test-org-table-loeb-parity--define G02 "Ranges in the current row."
                                    "| 1 | 2 | 3 |   |\n| 4 | 5 | 6 |   |\n#+TBLFM: $4=vsum($1..$3)"
                                    "| 1 | 2 | 3 |   |\n#+TBLFM: $4=vsum($-3..$-1)"
                                    "| 1 | 2 | 3 |   |\n#+TBLFM: $4='(concat $1..$-1 \"/\" $-2..$3)"
                                    "| 1 | 2 | 3 |   |\n#+TBLFM: $4=vsum($3..$1)")

(test-org-table-loeb-parity--define G03
                                    "A range end without a column is in the current column."
                                    "| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n| 0 | 0 |   |\n#+TBLFM: @3$3=vsum(@1$1..@3)"
                                    "| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n| 0 | 0 |   |\n#+TBLFM: @3$3=vsum(@-1$-2..@-1)"
                                    "| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n| 0 |   | 0 |\n#+TBLFM: @3$2=vsum(@1..@2$3)"
                                    "| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n|   |   |   |\n#+TBLFM: @3='(concat @1$1..@2)")

(test-org-table-loeb-parity--define G04 "Bare row ranges."
                                    "| 10 |\n| 20 |\n| 30 |\n|    |\n#+TBLFM: @>$1=vsum(@2..@-1)"
                                    "| 1 | 2 |\n| 3 | 4 |\n|   |   |\n#+TBLFM: @>=vsum(@<..@-1)"
                                    "| h | h |\n|---+---|\n| 1 | 2 |\n| 3 | 4 |\n|---+---|\n|   |   |\n#+TBLFM: @>=vsum(@I..@II)")

(test-org-table-loeb-parity--define G05 "The short form @I..II."
                                    "| h |\n|---|\n| 1 |\n| 2 |\n|---|\n|   |\n#+TBLFM: @>$1=vsum(@I..II)"
                                    "| h | h |\n|---+---|\n| 1 | 5 |\n| 2 | 6 |\n|---+---|\n|   |   |\n#+TBLFM: @>$1=vmean(@I..II)::@>$2=vsum(@I$1..II$2)")

(test-org-table-loeb-parity--define G06 "Hlines inside a range are skipped."
                                    "| 1 |   |\n|---+---|\n| 2 |   |\n| 3 |   |\n|---+---|\n| 4 |   |\n#+TBLFM: @1$2=vsum(@1$1..@>$1)::@>$2='(concat @<$1..@>$1)"
                                    "| a | b |\n|---+---|\n| 1 |   |\n| 2 |   |\n|---+---|\n| 5 |   |\n#+TBLFM: $2=vsum(@I..@II)::@>$2=vsum(@-II..@-I)")

(test-org-table-loeb-parity--define G07
                                    "A range of one field is substituted as a field."
                                    "| 1 |   |\n#+TBLFM: $2=@1$1..@1$1"
                                    "| x |   |\n#+TBLFM: $2='(concat \"<\" @1$1..@1$1 \">\")"
                                    "| h | 2 |\n|---+---|\n| 3 |   |\n| 4 |   |\n#+TBLFM: $2=vsum(@I..@I)"
                                    "|   |   |\n#+TBLFM: $2=@1$1..@1$1;E")

(test-org-table-loeb-parity--define G08 "Empty fields are dropped from ranges."
                                    "| 1 |   | 3 |   |\n|   |   |   |   |\n#+TBLFM: $4=vmean($1..$3)"
                                    "| 1 |   | 3 |   |\n|   |   |   |   |\n#+TBLFM: $4='(length (list $1..$3))"
                                    "| 1 |   | 3 |   |\n|   |   |   |   |\n#+TBLFM: $4='(length (list $1..$3));E"
                                    "| 1 |   | 3 |   |\n|   |   |   |   |\n#+TBLFM: $4=vmean($1..$3);E"
                                    "| 1 |   | 3 |   |\n|   |   |   |   |\n#+TBLFM: $4=vmean($1..$3);EN")

(test-org-table-loeb-parity--define G09 "A row range out of bounds."
                                    "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: $2=vsum($1..$9)"
                                    "| 1 | 2 | 3 |\n#+TBLFM: @1$1=vsum($-5..$3)"
                                    "| 1 | 2 | 3 |\n#+TBLFM: @1$3=vsum($+1..$+2)")

(test-org-table-loeb-parity--define G10
                                    "A range corner beyond the end of its line."
                                    "| 1 | 2 | 3 |\n| 4 | 5 |\n#+TBLFM: @1$1=vsum(@1$2..@2$3)"
                                    "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: $2=@1$1..@2$5"
                                    "| 1 | 2 |\n| 4 | 5 | 6 |\n#+TBLFM: @1$1=vsum(@1$3..@2$3)")

(test-org-table-loeb-parity--define G11 "First/last and named columns in ranges."
                                    "| 1 | 2 | 3 | 4 |   |\n#+TBLFM: $>=vsum($<<..$>>)"
                                    "| ! | P | Q | R |   |\n| # | 1 | 2 | 3 |   |\n| # | 4 | 5 | 6 |   |\n#+TBLFM: $5=vsum($P..$R)"
                                    "| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n|   |   |   |\n#+TBLFM: @>$>=vsum(@<$<..@>>$>)")

(test-org-table-loeb-parity--define G12
                                    "A replacement containing the formula is an invalid reference."
                                    "| a@1$1 |   |\n#+TBLFM: $2=@1$1"
                                    "| vsum(@1$1..@1$1) |   |\n#+TBLFM: $2=vsum(@1$1..@1$1)")

(test-org-table-loeb-parity--define G13
                                    "A lone @ in a formula ends the substitution of ranges."
                                    "| 1 | x@y |   |\n#+TBLFM: $3='(concat \"a@b\" @1$1)"
                                    "| 1 | x@y |   |\n#+TBLFM: $3='(concat @1$1 \"a@b\")")

;;;; 3. Names, parameters and constants

(test-org-table-loeb-parity--define N01 "Column names."
                                    "| ! | a | b | sum |\n|---+---+---+-----|\n| # | 1 | 2 |     |\n| # | 3 | 4 |     |\n#+TBLFM: $sum=$a+$b"
                                    "| ! | a | b | sum |\n|---+---+---+-----|\n| # | 1 | 2 |     |\n| # | 3 | 4 |     |\n#+TBLFM: $4=$a+$b::@3$sum=$a*$b"
                                    "| ! | name | val |\n|---+------+-----|\n|   |   aa |  10 |\n|   |   bb |  20 |\n#+TBLFM: $val=$val+0")

(test-org-table-loeb-parity--define N02 "Parameters from $ lines."
                                    "| $ | max=50 | min=5 |\n| # | 10 |   |\n| # | 20 |   |\n#+TBLFM: $3=$2*$max/$min"
                                    "| # | 10 |   |\n| $ | k=2 |   |\n| $ | j=3 |   |\n#+TBLFM: $3='(* $2 $k $j);N")

(test-org-table-loeb-parity--define N03 "Field names from ^ and _ lines."
                                    "|   | 1 | 2 |   |\n| ^ | a | b | c |\n#+TBLFM: $c=$a+$b"
                                    "| _ | a | b | c |\n|   | 1 | 2 |   |\n#+TBLFM: $c=$a+$b"
                                    "| ^ | a |\n| # | 5 |\n| # |   |\n#+TBLFM: @3$2=$a+1::$a=9"
                                    "| _ | a |\n| # | 5 |\n| # |   |\n#+TBLFM: $a=$a+1"
                                    "| # | 5 |   |\n| ^ | x | y |\n| # | 7 |   |\n#+TBLFM: $y=$x*2::@3$3=$y+$2")

(ert-deftest test-org-table-loeb-parity/N04 ()
  "Constants from `org-table-formula-constants' and #+CONSTANTS."
  (let ((org-table-formula-constants '(("c" . "299792458.") ("k" . "7"))))
    (test-org-table-loeb-parity--both
     "| 2 |   |   |\n#+TBLFM: $2=$1*$c::$3='(* $1 $k);N")
    (let ((values (test-org-table-loeb-parity--with-engines
                   "#+CONSTANTS: c=3 eps=2.4e-6\n\n| 2 |   |   |\n#+TBLFM: $2=$1*$c::$3=$eps*$k"
                   (lambda ()
                     ;; Read the keyword.
                     (org-mode)
                     (goto-char (point-min))
                     (search-forward "| 2")
                     (org-table-recalculate 'all)
                     (buffer-string)))))
      (should (equal (car values) (cadr values)))
      (should (string-match-p "| 2 | 6 | 1.68e-5 |" (cadr values))))))

(test-org-table-loeb-parity--define N05 "Entry properties as constants."
                                    "* H\n:PROPERTIES:\n:rate: 4\n:END:\n** Sub\n| 2 |   |\n| 3 |   |\n#+TBLFM: $2=$1*$PROP_rate"
                                    "* H\n:PROPERTIES:\n:time_constant: 1:30\n:END:\n|   |\n#+TBLFM: $1=2*$PROP_time_constant;T"
                                    "* H\n| 2 |   |\n#+TBLFM: $2=$1*$PROP_missing")

(test-org-table-loeb-parity--define N07 "Undefined names."
                                    "| 2 |   |\n#+TBLFM: $2=$1*$nosuch"
                                    "| 2 |   |\n#+TBLFM: $2='(concat $1 \"$nosuch\")")

(test-org-table-loeb-parity--define N08
                                    "Names are parenthesized in Calc formulas and bare in Lisp ones."
                                    "| $ | x=1+1 |   |\n| # | 3 |   |\n#+TBLFM: $3=$2*$x"
                                    "| $ | x=5 |   |\n| # | 3 |   |\n#+TBLFM: $3='(+ $x 1)"
                                    "| $ | x=abc |   |\n| # | 3 |   |\n#+TBLFM: $3='(concat \"$x\" $2)")

(test-org-table-loeb-parity--define N09 "Named durations."
                                    "| $ | d=1:30 |   |\n| # | 0:45 |   |\n#+TBLFM: $3=$d+$2;T"
                                    "| $ | d=1:30 |   |\n| # | 0:45 |   |\n#+TBLFM: $3=$d+$2;t"
                                    "| $ | d=1:30 |   |\n| # | 0:45 |   |\n#+TBLFM: $3=$d+$2;U"
                                    "| $ | d=1:30 |   |\n| # | 0:45 |   |\n#+TBLFM: $3='(concat \"$d\" $2)")

(test-org-table-loeb-parity--define N10
                                    "Names inside remote references belong to the remote table."
                                    "#+NAME: src\n| ! | val |\n| # | 5 |\n| ^ | top |\n\n| ! | val |   |\n| # | 100 |   |\n#+TBLFM: $3=remote(src, @2$val)+$val+remote(src, $top)")

(test-org-table-loeb-parity--define N11 "The % parameter prefixes mode strings."
                                    "| $ | %=%.2f |   |\n| # | 3 |   |\n| # | 5 |   |\n#+TBLFM: $3=$2/7;"
                                    "| $ | %=%.2f |   |\n| # | 3 |   |\n| # | 5 |   |\n#+TBLFM: $3=$2/7;N"
                                    "| $ | %=%.2f |   |\n| # | 3 |   |\n| # | 5 |   |\n#+TBLFM: $3=$2/7")

(ert-deftest test-org-table-loeb-parity/N12 ()
  "Recalculation substitutes names whatever `org-table-formula-use-constants'."
  (let ((org-table-formula-use-constants nil)
        (org-table-formula-constants '(("k" . "7"))))
    (test-org-table-loeb-parity--both "| 2 |   |\n#+TBLFM: $2=$1*$k")))

;;;; 4. Remote references

(test-org-table-loeb-parity--define X01 "Remote fields and ranges by name."
                                    "#+NAME: table\n|   | x   42 |   |\n\n| replace | replace |\n#+TBLFM: $1 = '(identity remote(table, @1$2)) :: $2 = 2 * remote(table, @1$2)"
                                    "#+TBLNAME: src\n| 1 | 2 |\n| 3 | 4 |\n\n|   |   |   |\n#+TBLFM: @1$1=vsum(remote(src, @1$1..@2$2))::@1$2=remote(src,@2$1)::@1$3='(concat remote( src , @1$1..@1$2 ))")

(test-org-table-loeb-parity--define X03
                                    "Remote references in the syntax of the remote table."
                                    "#+NAME: src\n| 1 | 2 | 3 |\n|---+---+---|\n| 4 | 5 | 6 |\n| 7 | 8 | 9 |\n\n|   |   |   |   |\n#+TBLFM: @1$1=remote(src, @>$>)::@1$2=vsum(remote(src, @I..@II))::@1$3=vsum(remote(src, @I$<..@>$>>))::@1$4=remote(src, @<<$<<)")

(test-org-table-loeb-parity--define X04 "Indirect remote references."
                                    "#+NAME: 2012\n| amount |\n|--------|\n|      1 |\n|      2 |\n|--------|\n|      3 |\n\n#+NAME: 2013\n| amount |\n|--------|\n|      4 |\n|      8 |\n|--------|\n|     12 |\n\n#+NAME: summary\n|  year | amount  |\n|-------+---------|\n|  2012 | replace |\n|  2013 | replace |\n|-------+---------|\n| total | replace |\n#+TBLFM: @<<$2..@>>$2 = remote($<, @>$1) :: @>$2 = vsum(@I..@II)"
                                    "#+NAME: 2012\n| 3 |\n\n#+NAME: 2013\n| 12 |\n\n| year   |    2012 |    2013 | total   |\n|--------+---------+---------+---------|\n| amount | replace | replace | replace |\n#+TBLFM: @2$<<..@2$>> = '(identity remote(@<, @>$1)); N :: @2$> = '(+ $<<..$>>); N"
                                    "#+NAME: a\n| 3 |\n\n|   |   |\n#+TBLFM: $2=remote($1, @1$1)")

(test-org-table-loeb-parity--define X05
                                    "Field coordinates inside remote references."
                                    "#+NAME: FOO\n| a | 1 |\n| b | 2 |\n| c | 3 |\n\n|   |   |   |\n|   |   |   |\n|   |   |   |\n#+TBLFM: $2='(identity remote(FOO, @@#$1))::$3=remote(FOO, @@#$2)*2"
                                    "#+NAME: FOO\n| 1 | 2 | 3 |\n\n|   |   |   |\n|   |   |   |\n|   |   |   |\n#+TBLFM: @3=2*remote(FOO, @1$$#)"
                                    "#+NAME: FOO\n| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n\n|   |   |\n|   |   |\n|   |   |\n#+TBLFM: @<$<..@>$>=remote(FOO, @$#$@#)")

(test-org-table-loeb-parity--define X06 "A missing remote table."
                                    "| 1 |   |\n#+TBLFM: $2=remote(nowhere, @1$1)"
                                    "#+NAME: src\n| 1 |\n\n| 1 |   |\n#+TBLFM: $2=remote(src, @7$1)")

(test-org-table-loeb-parity--define X07 "Remote durations."
                                    "#+NAME: src\n| 1:30 | 0:45 |\n\n| 0:15 |   |   |\n#+TBLFM: $2=remote(src, @1$1)+$1;T::$3=vsum(remote(src, @1$1..@1$2));U")

(test-org-table-loeb-parity--define X08 "Remote values and the E, N and L flags."
                                    "#+NAME: src\n| 1 |   | x |\n\n|   |   |   |   |   |\n#+TBLFM: @1$1=vmean(remote(src, @1$1..@1$3));EN::@1$2='(length '(remote(src, @1$1..@1$3)));E::@1$3='(length '(remote(src, @1$1..@1$3)))::@1$4='(concat \"remote(src, @1$3)\");L::@1$5=remote(src, @1$2);E")

;;;; 5. Mode flags

(test-org-table-loeb-parity--define M01
                                    "The mode string starts after the last semicolon."
                                    "| a |   |\n#+TBLFM: $2='(concat $1 \";\");"
                                    "| a |   |\n#+TBLFM: $2='(concat $1 \";\")"
                                    "| a |   |\n#+TBLFM: $2='(concat $1 \";N\" \";x\");L"
                                    "| 3 |   |\n#+TBLFM: $2=$1/7;%.2f;%.3f")

(test-org-table-loeb-parity--define M02 "Precision and float formats."
                                    "| 1234.5678 |   |   |   |   |\n| 0.000123 |   |   |   |   |\n#+TBLFM: $2=$1/3;n3::$3=$1/3;s3::$4=$1/3;e2::$5=$1/3;f4"
                                    "| 1234.5678 |   |   |   |   |\n| 0.000123 |   |   |   |   |\n#+TBLFM: $2=$1/3;n-3::$3=$1/3;s-3::$4=$1/3;e-2::$5=$1/3;f-4"
                                    "| 2 |   |   |\n#+TBLFM: $2=sqrt($1);p20::$3=sqrt($1);p3"
                                    "| 5 |   |   |\n#+TBLFM: $2=$1/4;f-1::$3=$1/2;f-2")

(test-org-table-loeb-parity--define M03 "Angle, fraction, symbolic and unit modes."
                                    "| 30 |   |   |\n#+TBLFM: $2=sin($1);D::$3=sin($1);R"
                                    "| 3 | 6 |   |   |\n#+TBLFM: $3=$1/$2;F::$4=sqrt($1*$2);S"
                                    "| 3 cm | 2 m |   |   |\n#+TBLFM: $3=$1*$2;u::$4=$1*$2"
                                    "| 45 |   |\n#+TBLFM: $2=tan($1);Dp3s1")

(test-org-table-loeb-parity--define M04 "N: everything is a number."
                                    "| 1 | abc |   | 2x |   |   |\n#+TBLFM: $5=$1+$2+$3+$4;N::$6='(+ $1 $2 $3 $4);N"
                                    "| 1 | abc |   | 2x |   |\n#+TBLFM: $5=vsum($1..$4);N"
                                    "| 1 | abc |   | 2x |   |\n#+TBLFM: $5='(list $1..$4);N")

(test-org-table-loeb-parity--define M05 "E: empty fields are kept."
                                    "|   | 1 |   |   |\n#+TBLFM: $3=$1;E::$4=$1+$2;E"
                                    "|   | 1 |   |   |\n#+TBLFM: $3='(identity $1);E::$4='(concat $1 $2 \"x\");E"
                                    "|   | 1 |   |   |\n#+TBLFM: $4=vsum($1..$3);E"
                                    "|   | 1 |   |   |\n#+TBLFM: $4='(length (list $1..$3));E")

(test-org-table-loeb-parity--define M06 "EN: empty fields count as 0."
                                    "|   | 1 |   |   |\n#+TBLFM: $3=$1;EN::$4=$1+$2;EN"
                                    "|   | 1 |   |   |\n#+TBLFM: $3='(identity $1);EN::$4='(+ $1 $2);EN"
                                    "|   | 1 |   |   |\n#+TBLFM: $4=vmean($1..$3);EN"
                                    "|   | 1 |   |   |\n#+TBLFM: $4='(length (list $1..$3));EN")

(test-org-table-loeb-parity--define M07 "L: literal interpolation."
                                    "| hello world | 0 | 5 |   |\n#+TBLFM: @1$4='(substring \"$1\" $2 $3);L"
                                    "| a | 1 |   |   |\n#+TBLFM: $3='(identity \"$1\");L::$4='(+ $2 $2);L"
                                    "| a |   |   |   |\n#+TBLFM: $3='(identity \"$2\");EL::$4='(concat \"\\\"\" $1 \"\\\"\");EL"
                                    "| a | b | c |   |\n#+TBLFM: $4='(length '($1..$3));L"
                                    "| hello |   |\n#+TBLFM: @1$2='(concat $1 \" world\");L")

(test-org-table-loeb-parity--define M08 "References without flags."
                                    "|   | 1 |   |   |\n#+TBLFM: $3=$1::$4=$1+$2"
                                    "|   | 1 |   |   |\n#+TBLFM: $3='(identity $1)::$4='(concat $1 $2)"
                                    "| 1+1 | 2 |   |\n#+TBLFM: $3=$1*$2"
                                    "| -3 | 2 |   |\n#+TBLFM: $3=$2-$1")

(test-org-table-loeb-parity--define M09 "Quoted references and nan."
                                    "| 1 |   |   |\n| 1 | 2 |   |\n#+TBLFM: $3=if(\"$1\" == \"nan\" || \"$2\" == \"nan\", string(\"\"), $1 + $2); E"
                                    "|   |   |\n| 1 |   |\n#+TBLFM: $2 = if(\"$1\" == \"nan\", string(\"\"), $1 + 1); E"
                                    "|   |   |\n| 1 |   |\n#+TBLFM: $2 = if(\"$1\" == \"nan\", string(\"\"), $1 + 1)"
                                    "|   |   |\n| nan |   |\n#+TBLFM: $2 = if(\"$1\" == \"(nan)\", 1, 0); E")

(test-org-table-loeb-parity--define M10 "Quoted ranges."
                                    "|   |   |   |   |\n| 1 |   | 3 |   |\n#+TBLFM: $4=if(\"$1..$3\" == \"[]\", string(\"\"), vmean($1..$3))"
                                    "|   |   |   |   |\n| 1 |   | 3 |   |\n#+TBLFM: $4=if(typeof(vmean($1..$3)) == 12, string(\"\"), vmean($1..$3)); E")

(test-org-table-loeb-parity--define M11
                                    "Mode letters are removed from the format string."
                                    "| 1.5 | 2 |   |\n#+TBLFM: $3=$1*$2;%d items"
                                    "| 1.5 | 2 |   |\n#+TBLFM: $3=$1*$2;%.1f kg"
                                    "| 1.5 | 2 |   |\n#+TBLFM: $3=$1*$2;%.1f EUR")

(test-org-table-loeb-parity--define M12 "Numeric Calc evaluation with N."
                                    "| abc | 2 |   |   |\n#+TBLFM: $3=$1+$2;N::$4=$1+$2"
                                    "| 1/3 | 2 |   |   |\n#+TBLFM: $3=$1+$2;N::$4=$1+$2;EN"
                                    "| x |   |\n#+TBLFM: $2=2*$1+y;N")

(ert-deftest test-org-table-loeb-parity/M13 ()
  "`org-calc-default-modes' supplies the default Calc modes."
  (let ((org-calc-default-modes (copy-sequence org-calc-default-modes)))
    (setq org-calc-default-modes
          (plist-put org-calc-default-modes 'calc-float-format '(float 3)))
    (setq org-calc-default-modes
          (plist-put org-calc-default-modes 'calc-angle-mode 'rad))
    (test-org-table-loeb-parity--both
     "| 2 |   |   |\n#+TBLFM: $2=sqrt($1)::$3=sin($1)")
    (should (string-match-p
             "| 2 | 1.41 |"
             (test-org-table-loeb-parity--loeb
              "| 2 |   |   |\n#+TBLFM: $2=sqrt($1)::$3=sin($1)")))))

;;;; 6. Result formatting

(test-org-table-loeb-parity--define F01 "Format strings."
                                    "| 3 |   |   |\n#+TBLFM: $2=$1/7;%.3f::$3=$1*1000;%d"
                                    "| 3 |   |\n#+TBLFM: $2='(/ $1 7.0);N%.2f"
                                    "| 1 |   |\n| 2 |   |\n#+TBLFM: @1$2='(+ 1 2)::@2$2='(concat \"a\" \"b\");%s!"
                                    "| 3 |   |\n#+TBLFM: $2=sin($1);Dp3%.1e")

(test-org-table-loeb-parity--define F02 "Calc errors."
                                    "| 1 | 2 |   |\n#+TBLFM: $3=$1 +"
                                    "| 1 | 2 |   |\n#+TBLFM: $3=$1 +;%.2f"
                                    "| 1 | 2 |   |\n#+TBLFM: $3=($1"
                                    "| 1 | 2 |   |\n#+TBLFM: $3=$1 $2 )")

(ert-deftest test-org-table-loeb-parity/F03 ()
  "`org-table-formula-field-format' wraps every result."
  (let ((org-table-formula-field-format "~%s~"))
    (test-org-table-loeb-parity--both "| 1 |   |   |\n#+TBLFM: $2=$1+1")
    (test-org-table-loeb-parity--strict
     "| 1 |   |   |\n#+TBLFM: $2=$1+1::$3='(concat $2 \"x\")")
    (should (equal (test-org-table-loeb-parity--loeb
                    "| 1 |   |\n#+TBLFM: $2=$1+1")
                   "| 1 | ~2~ |\n#+TBLFM: $2=$1+1"))))

(test-org-table-loeb-parity--define F04
                                    "Active timestamps in results become inactive."
                                    "| <2026-01-05 Mon> |   |   |\n#+TBLFM: $2=$1+1::$3='(concat $1)"
                                    "| <2026-01-05 Mon 10:00> |   |\n#+TBLFM: $2=$1+1")

(test-org-table-loeb-parity--define F05 "Timestamps in Calc formulas."
                                    "| 2026-01-05 Mon | [2026-01-01 Thu] |   |   |\n#+TBLFM: $3=<2026-01-05 Mon>-$2::$4=$2+1"
                                    "| [2026-01-05 Mon] | [2026-01-01 Thu] |   |\n#+TBLFM: $3=$1-$2"
                                    "| [2026-01-05 Mon 12:00] | [2026-01-01 Thu 06:00] |   |\n#+TBLFM: $3=$1-$2")

(test-org-table-loeb-parity--define F06 "Newlines are removed from results."
                                    "| a b | 2 |   |\n#+TBLFM: $3='(concat $1 \"\\n\" $2)"
                                    "| a b | 2 |   |\n#+TBLFM: $3='(concat \"\\n\\n\" $1 \"\\n\")"
                                    (:strict "| a b | 2 |   |   |\n#+TBLFM: $3='(concat $1 \"\\n\" $2)::$4='(length $3)"))

(test-org-table-loeb-parity--define F07 "Empty results."
                                    "| 1 | x |\n| 30 | x |\n#+TBLFM: $2=if($1 < 20, teen, string(\"\"))"
                                    "| 1 | x |\n#+TBLFM: $2='(concat)"
                                    "| 1 | x |\n#+TBLFM: $2=string(\"a b\")")

(test-org-table-loeb-parity--define F08 "Symbolic Calc results."
                                    "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: $2=1/0"
                                    "| x |   |   |\n#+TBLFM: $2=$1+1::$3=2*$1+$1"
                                    "| exp(x) | 2 | x |   |\n| tan(x) | 3 | x |   |\n#+TBLFM: $4=taylor($1,$3,$2);n3")

(test-org-table-loeb-parity--define F09 "Float formats from the Worg FAQ."
                                    "| 1 |   |   |   |   |   |\n| 0 |   |   |   |   |   |\n| 1.0 |   |   |   |   |   |\n| 0.0 |   |   |   |   |   |\n| 1.0001666 |   |   |   |   |   |\n| 0.0001666 |   |   |   |   |   |\n| 1.0016666 |   |   |   |   |   |\n| 0.0016666 |   |   |   |   |   |\n#+TBLFM: $2 = $1; f3 :: $3 = $1; f-3 :: $4 = $1 +.0; f3 :: $5 = $1 +.0; f-3 :: $6 = $1; %.3f"
                                    "| 1 |   |   |\n| 1 + 1 / 2 * 3 * 1e19 |   |   |\n| 0 + 1 / 2 * 3 * 1e18 |   |   |\n#+TBLFM: $2 = $1; p20 f19 :: $3 = $1 +.0; p20 f-19"
                                    "| 1 / 2 * 3 |   |   |\n#+TBLFM: $2 = $1; p20 %.14f :: $3 = $1 +.0; p20 f-14")

;;;; 7. Lisp formulas

(test-org-table-loeb-parity--define L01 "Lisp formulas are read and evaluated."
                                    "| 2 |   |\n#+TBLFM: $2='(let ((x 2)) (* x 3))"
                                    "| 2 |   |\n#+TBLFM: $2='(progn (defvar test-org-table-loeb-parity--v 4) (* 2 test-org-table-loeb-parity--v))"
                                    "| 2 |   |\n#+TBLFM: $2='(if (string= $1 \"2\") \"two\" \"other\")"
                                    "| 2 |   |\n#+TBLFM: $2='(concat $1"
                                    "| 2 |   |\n#+TBLFM: $2='(funcall (lambda (x) (concat x x)) $1)")

(test-org-table-loeb-parity--define L02 "Fields as strings or numbers."
                                    "| 3 | 4 | a\"b | \\ |   |   |\n#+TBLFM: $5='(concat $1 $2 $3 $4)::$6='(+ $1 $2);N"
                                    "| 3 | 4 |   |\n#+TBLFM: $3='(/ (+ $1 $2) 2);N"
                                    "| 3.5 | -4 |   |\n#+TBLFM: $3='(list (type-of $1) (type-of $2))")

(test-org-table-loeb-parity--define L03 "Ranges as space-separated elements."
                                    "| 1 | 2 | 3 | 4 |   |\n#+TBLFM: $5='(apply #'+ '($1..$4));N"
                                    "| a | b |\n| c | d |\n|   |   |\n#+TBLFM: @3$1='(mapconcat #'identity (list @1$1..@2$2) \"-\")::@3$2='(vector @1$1..@2$2)"
                                    (:strict "| 1 | 2 |\n| 3 | 4 |\n|   |   |\n#+TBLFM: @>$1 = '(+ @<..@>>); N :: $2 = '(* 2 $1); N"))

(test-org-table-loeb-parity--define L04 "Values returned by Lisp formulas."
                                    "|   |   |   |   |   |   |\n#+TBLFM: @1$1='(+ 1 2)::@1$2='(/ 1.0 3)::@1$3='(ignore)::@1$4='(quote sym)::@1$5='(list 1 2)::@1$6='(vector 1 2)"
                                    "|   |   |   |\n#+TBLFM: @1$1='(identity t)::@1$2='(cons 1 2)::@1$3='(string ?a)"
                                    "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: $2='(list 1 2)::@1$1='(ignore)")

(test-org-table-loeb-parity--define L05 "Errors in Lisp formulas."
                                    "| 1 |   |\n#+TBLFM: $2='(car 1)"
                                    "| 1 |   |\n#+TBLFM: $2='(error \"boom\");%.2f"
                                    "| 1 |   |\n#+TBLFM: $2='(no-such-function-here $1)"
                                    "| a |   |\n#+TBLFM: $2='(+ $1 1)")

(test-org-table-loeb-parity--define L06 "Lookup functions."
                                    "| a | 1 |   |\n| b | 2 |   |\n| a | 3 |   |\n#+TBLFM: $3='(org-lookup-first $1 '(@1$1..@>$1) '(@1$2..@>$2))"
                                    "| a | 1 |   |\n| b | 2 |   |\n| a | 3 |   |\n#+TBLFM: $3='(org-lookup-last $1 '(@1$1..@>$1) '(@1$2..@>$2))"
                                    "| a | 1 |   |\n| b | 2 |   |\n| a | 3 |   |\n#+TBLFM: $3='(apply #'+ (org-lookup-all $1 '(@1$1..@>$1) '(@1$2..@>$2)));L"
                                    "| 5 |   |\n| 2 |   |\n| 9 |   |\n#+TBLFM: $2='(+ 1 (length (org-lookup-all $1 '(@1$1..@>$1) nil '<)));N")

(test-org-table-loeb-parity--define L07 "Lisp formulas looking at point."
                                    "| a |   |\n| b |   |\n#+TBLFM: $2='(format \"%s%d\" $1 (org-table-current-dline))"
                                    "| a |   |   |\n|---+---+---|\n| b |   |   |\n#+TBLFM: @2$2..@2$3='(format \"%d/%d\" (org-table-current-dline) (org-table-current-column))"
                                    "| a |   |\n| b |   |\n#+TBLFM: $2='(org-table-get nil 1)")

(test-org-table-loeb-parity--define L08 "Lisp formulas with durations."
                                    "| 1:30 | 0:45 |   |   |   |\n#+TBLFM: $3='(+ $1 $2);T::$4='(+ $1 $2);U::$5='(+ $1 $2);t"
                                    "| 1:30 | 0:45 |   |\n#+TBLFM: $3='(- $2 $1);T"
                                    "| 1:30 | 0:45 |   |\n#+TBLFM: $3='(concat \"x\");T")

(test-org-table-loeb-parity--define L09 "Helper functions such as orgtbl-ascii-draw."
                                    "|  0 |   |\n| 12 |   |\n| 24 |   |\n#+TBLFM: $2 = '(orgtbl-ascii-draw $1 0 24 3 \" 12345678\")"
                                    "|  0 |   |\n|  2 |   |\n#+TBLFM: $2 = '(orgtbl-ascii-draw $1 0 3 3 \"$-\")")

;;;; 8. Durations

(test-org-table-loeb-parity--define D01 "Duration output formats."
                                    "|  Task 1 |   Task 2 |    Total |\n|---------+----------+----------|\n|    2:12 |     1:47 |          |\n|    2:12 |     1:47 |          |\n| 3:02:20 | -2:07:00 |          |\n#+TBLFM: @2$3=$1+$2;T::@3$3=$1+$2;U::@4$3=$1+$2;t")

(ert-deftest test-org-table-loeb-parity/D02 ()
  "Duration options."
  (dolist (org-table-duration-hour-zero-padding '(t nil))
    (dolist (org-table-duration-custom-format
             '(hours minutes seconds days hh:mm))
      (test-org-table-loeb-parity--both
       "| 2:12 | 1:47:30 |   |   |   |\n#+TBLFM: $3=$1+$2;T::$4=$1+$2;U::$5=$1+$2;t")))
  (let ((org-table-duration-hour-zero-padding nil))
    (should (string-match-p
             "| 3:59:30 | 3:59 |"
             (test-org-table-loeb-parity--loeb
              "| 2:12 | 1:47:30 |   |   |\n#+TBLFM: $3=$1+$2;T::$4=$1+$2;U")))))

(test-org-table-loeb-parity--define D03 "Duration inputs."
                                    "| 1:30 | -0:45 | 90 |   |   |\n#+TBLFM: $4=$1+$2+$3;T::$5=$2-$1;T"
                                    "| 1:30:15 | 0:00:50 |   |\n#+TBLFM: $3=$1+$2;T"
                                    "| 100:00 | 23:59:59 |   |\n#+TBLFM: $3=$1+$2;T"
                                    "| 1:30 | abc |   |\n#+TBLFM: $3=$1+$2;T")

(test-org-table-loeb-parity--define D04 "An empty duration result stays empty."
                                    "| 1:30 |   |\n#+TBLFM: $2=string(\"\");T"
                                    "| 1:30 |   |\n#+TBLFM: $2=if($1 > 0, string(\"\"), 1);t")

(test-org-table-loeb-parity--define D05 "A duration literal as formula."
                                    "|   |   |   |\n#+TBLFM: $1=1:30;T::$2=1:30:45;U::$3=0:30;t"
                                    "| 1:30 | 0:45 |   |\n#+TBLFM: $3=$1+$2;T::@1$1=1:30")

(test-org-table-loeb-parity--define D06 "Durations in ranges."
                                    "| 1:30 | 0:45 |   | 2:00 |   |   |\n#+TBLFM: $5=vsum($1..$4);T::$6=vmean($1..$4);U"
                                    "| 1:30 |\n| 0:45 |\n|      |\n#+TBLFM: @>$1=vsum(@1..@-1);T"
                                    "| 1:30 | 0:45 |   |\n#+TBLFM: $3='(+ $1..$2);T")

(test-org-table-loeb-parity--define D07 "Duration flags imply N."
                                    "| 1:30 | x |   |   |\n#+TBLFM: $3=$1+$2;T::$4=$1+$2;TE")

(test-org-table-loeb-parity--define D08 "Timestamps are not durations."
                                    "| [2026-01-05 Mon 10:30] | 1:00 |   |\n#+TBLFM: $3=$2*2;T"
                                    "| <2026-01-05 Mon 10:30> | 1:00 |   |\n#+TBLFM: $3='(concat $1);T")

;;;; 9. Formula targets

(test-org-table-loeb-parity--define T01 "Column formulas."
                                    "| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n#+TBLFM: $<=9::$>=8"
                                    "| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n#+TBLFM: $2=$1*2"
                                    "| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n#+TBLFM: $>>=$<+$>")

(test-org-table-loeb-parity--define T02 "Field formulas."
                                    "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: @2$2=@1$1+@1$2+@2$1"
                                    "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: @>$2=7::@<$<=8"
                                    "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: @>>$>>=5")

(test-org-table-loeb-parity--define T03 "Row formulas."
                                    "| 1 | 2 |\n| 3 | 4 |\n|   |   |\n#+TBLFM: @3=@1+@2"
                                    "| 1 | 2 |\n| 3 | 4 |\n|   |   |\n#+TBLFM: @>=vsum(@1..@2)"
                                    "| 1 | 2 |\n|---+---|\n| 3 | 4 |\n|   |   |\n#+TBLFM: @2=$#*@1")

(test-org-table-loeb-parity--define T04 "Range formulas."
                                    "| 1 | 2 |   |\n| 4 | 5 |   |\n#+TBLFM: @1$3..@2$3=$1+$2"
                                    "|   |   |   |\n|   |   |   |\n|   |   |   |\n#+TBLFM: @1$1..@3$3=@#*$#"
                                    "| 1 | 2 | 3 |\n|   |   |   |\n|   |   |   |\n#+TBLFM: @2$1..@>$>=@-1+1"
                                    "| h | h |\n|---+---|\n| 1 |   |\n| 2 |   |\n|---+---|\n| 3 |   |\n#+TBLFM: @2$2..@II$2=$1*2"
                                    "| 1 | 2 | 3 |\n|   |   |   |\n#+TBLFM: @2$3..@2$1=@1*2"
                                    "| 1 | 2 | 3 |\n|   |   |   |\n#+TBLFM: @2$<<..@2$>=@1*2")

(test-org-table-loeb-parity--define T05 "Named field formulas."
                                    "| ^ | name |\n| # | 5 |\n| ^ | total |\n#+TBLFM: $name=1"
                                    "|   | 5 |   |\n| ^ | a | b |\n#+TBLFM: $b=$a*3"
                                    "| _ | a | b |\n| # | 5 |   |\n#+TBLFM: $b=$a*3::$2=$2+1")

(test-org-table-loeb-parity--define T06
                                    "Field formulas take priority over column formulas."
                                    "| 1 |   |\n| 2 |   |\n| 3 |   |\n#+TBLFM: $2=$1*2::@2$2=99"
                                    "| 1 |   |\n| 2 |   |\n| 3 |   |\n#+TBLFM: $2=$1*2::@1$2..@2$2=77"
                                    "| 1 | 2 |   |\n| 4 | 5 |   |\n#+TBLFM: @1$3..@2$3=$1+$2::$3=0"
                                    "|   | 5 |   |\n| ^ | a | b |\n| # | 1 |   |\n#+TBLFM: $b=$a*3::$3=$2+1")

(test-org-table-loeb-parity--define T07 "Hline-relative targets are rejected."
                                    "| a | b |\n|---+---|\n| 1 |   |\n| 2 |   |\n#+TBLFM: @I$2=7"
                                    "| a | b |\n|---+---|\n| 1 |   |\n| 2 |   |\n#+TBLFM: @I$2..@>$2=$1*2"
                                    "| a | b |\n|---+---|\n| 1 |   |\n| 2 |   |\n#+TBLFM: @-I$2=7"
                                    "| 10 |\n|    |\n#+TBLFM: @I=99")

(test-org-table-loeb-parity--define T08 "$> over an existing column formula."
                                    "| 1 | 2 |\n#+TBLFM: $2=$1+1::$>=5"
                                    "| 1 | 2 |\n#+TBLFM: $<<=$1+1::$>=5"
                                    "| 1 | 2 |\n#+TBLFM: $<=5::$1=6")

(test-org-table-loeb-parity--define T09 "Several formulas for one field."
                                    "| 1 | 2 |\n#+TBLFM: @1$2=$1+1::@1$2..@1$2=$1+2"
                                    "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: @1=5::@1$1..@2$1=6"
                                    "|   | 5 |\n| ^ | a |\n#+TBLFM: $a=1::@1$2=2")

(test-org-table-loeb-parity--define T10 "Doubled definitions."
                                    "| 1 | 2 |\n#+TBLFM: $2=$1+1::$2=$1+2"
                                    "| 1 | 2 |\n#+TBLFM: @1$2=$1+1::@1$2=$1+2")

(test-org-table-loeb-parity--define T11 "Formulas are applied in classic order."
                                    (:strict "| 1 | 2 |   |\n| 4 | 5 |   |\n#+TBLFM: $10=1::$2=$1*2::$3=$2+1")
                                    (:strict "| 1 |   |   |\n| 2 |   |   |\n#+TBLFM: $2=$3+1::$3=$1+1")
                                    (:strict "| 1 |\n| 2 |\n| 3 |\n#+TBLFM: @1=@2+@3::@2=5")
                                    (:strict "| 1 |   |\n| 2 |   |\n#+TBLFM: $2=@>$1*10::@2$1=7")
                                    (:strict "|   |   |   |\n#+TBLFM: @1$3=@1$2+1::@1$2=@1$1+1::@1$1=1"))

(test-org-table-loeb-parity--define T12 "Only the first TBLFM line is active."
                                    "| 1 |   |\n#+TBLFM: $2=$1+1\n#+TBLFM: $2=$1+2"
                                    "| 1 |   |\n#+tblfm: $2=$1+1"
                                    "| 1 |   |\n\n#+TBLFM: $2=$1+1"
                                    "  | 1 |   |\n  #+TBLFM: $2=$1+1")

(ert-deftest test-org-table-loeb-parity/T13 ()
  "Columns created by formulas."
  (dolist (org-table-formula-create-columns '(nil t warn))
    (cl-letf (((symbol-function 'org-display-warning) #'ignore))
      (dolist (text '("| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: $5=$1+$2"
                      "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: @1$4=$1+$2"
                      "| h | h |\n|---+---|\n| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: $4=$1::@1$4=7"
                      "| h | h |\n|---+---|\n| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: $4=$1::@1$3=7"
                      "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: @2$4=1::@1$3=2"
                      "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: @1$1001=1"
                      "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: @1$3..@2$4=$1"
                      "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: $3=$4+1::$4=$1"))
        (test-org-table-loeb-parity--strict text))))
  (dolist (answer '(t nil))
    (let ((org-table-formula-create-columns 'prompt))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) answer)))
        (test-org-table-loeb-parity--both
         "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: @1$4=$1+$2")))))

(test-org-table-loeb-parity--define T14 "Unknown targets."
                                    "| 1 | 2 |\n#+TBLFM: $nosuch=1"
                                    "| 1 | 2 |\n#+TBLFM: xyz=1"
                                    "| 1 | 2 |\n#+TBLFM: @0$1=1")

;;;; 10. Column formula application

(test-org-table-loeb-parity--define C01 "The header is skipped."
                                    "| h | h |\n|---+---|\n| 1 |   |\n| 2 |   |\n#+TBLFM: $2=$1*2"
                                    "| h | h |\n| i | i |\n|---+---|\n| 1 |   |\n| 2 |   |\n#+TBLFM: $2=$1*2")

(test-org-table-loeb-parity--define C02 "Without a header every line is computed."
                                    "| 1 |   |\n| 2 |   |\n#+TBLFM: $2=$1*2"
                                    "|---+---|\n| 1 |   |\n| 2 |   |\n|---+---|\n#+TBLFM: $2=$1*2"
                                    "|---+---|\n| 1 |   |\n| 2 |   |\n#+TBLFM: $2=$1*2")

(test-org-table-loeb-parity--define C03 "Later hlines exclude nothing."
                                    "| h | h |\n|---+---|\n| 1 |   |\n|---+---|\n| 2 |   |\n|---+---|\n| 3 |   |\n#+TBLFM: $2=$1*2"
                                    "|---+---|\n| h | h |\n|---+---|\n| 1 |   |\n|---+---|\n| 2 |   |\n#+TBLFM: $2=$1*2")

(test-org-table-loeb-parity--define C04 "Tables with marked lines."
                                    "| h | h |\n|---+---|\n| # | 1 |\n|   | 2 |\n| * | 3 |\n#+TBLFM: $2=$2*10"
                                    "| ! | a |\n|---+---|\n| # | 1 |\n|   | 2 |\n#+TBLFM: $2=9"
                                    "| # | 1 |   |\n|---+---+---|\n| # | 2 |   |\n|   | 3 |   |\n#+TBLFM: $3=$2*2"
                                    "| x | 1 |   |\n|---+---+---|\n| #x | 2 |   |\n|   | 3 |   |\n#+TBLFM: $3=$2*2")

(test-org-table-loeb-parity--define C05 "Special lines are never computed."
                                    "| Header | a | b |\n|---+---+---|\n| ^ | 10 |   |\n| $ | 20 |   |\n| / | 30 |   |\n|   | 40 |   |\n| ! | 50 |   |\n#+TBLFM: $3=$2*2"
                                    "| a | b |\n|---+---|\n| / | 1 |\n|   | 2 |\n#+TBLFM: $2=9"
                                    "| / | 1 |   |\n|   | 2 |   |\n| _ | 3 |   |\n#+TBLFM: $3=$2*2")

(test-org-table-loeb-parity--define C06 "A table that is only a header."
                                    "| 1 |   |\n|---+---|\n#+TBLFM: $2=$1+1"
                                    "| 1 |   |\n| 2 |   |\n|---+---|\n#+TBLFM: $2=$1+1"
                                    "|---+---|\n|---+---|\n#+TBLFM: $2=1")

;;;; 11. Evaluation order, iteration and self-reference

(test-org-table-loeb-parity--define I01 "A formula may read its own field."
                                    "| 5 |   |\n#+TBLFM: $2=$0;%.1f::@1$1=$0;%.2f"
                                    "| 1 | 2 | 3 | 4 | 5 |   |\n#+TBLFM: $6=$>+$>>"
                                    "| 1 | 7 |\n| 2 | 8 |\n#+TBLFM: $2=vsum(@1..@2)"
                                    "| 3 |\n#+TBLFM: @1$1='(concat $1 $1)")

(ert-deftest test-org-table-loeb-parity/I02 ()
  "Forward references: DIFF-1.
With forward references resolved, one loeb pass gives the table
which the classic engine reaches by iterating.  Without, it gives
the table of one classic pass."
  (dolist (text '("| 1 |   |   |\n| 2 |   |   |\n#+TBLFM: $2=$3+1::$3=$1+1"
                  "|   |   |   |\n#+TBLFM: @1$3=@1$2+1::@1$2=@1$1+1::@1$1=1"
                  "| 1 |   |\n| 2 |   |\n|   |   |\n#+TBLFM: $2=@>$1*10::@3$1=vsum(@1..@2)"
                  "| 1 |   |   |   |\n| 2 |   |   |   |\n#+TBLFM: $2=$3+$4::$3=$4*2::$4=$1+1"))
    (test-org-table-loeb-parity--strict text)
    (let ((org-table-loeb-resolve-forward-references t))
      (should (equal (car (test-org-table-loeb--run-engine text 'loeb 'all))
                     (car (test-org-table-loeb--run-engine
                           text 'classic 'iterate)))))))

(test-org-table-loeb-parity--define I03 "Iteration."
                                    ("| 100 |    |\n#+TBLFM: @1$2=floor(($1+@1$2)/2)" 'iterate)
                                    ("| 100 |    |\n#+TBLFM: @1$2=floor(($1+@1$2)/2)" '(16))
                                    (:strict "| 1 |   |   |\n| 2 |   |   |\n#+TBLFM: $2=$3+1::$3=$1+1" 'iterate)
                                    ("| 8 | 0 |\n#+TBLFM: $1=floor($2/2)+4::$2=floor($1/2)" 'iterate))

(test-org-table-loeb-parity--define I04 "Iteration messages and failure."
                                    ("| 1 | 2 |\n#+TBLFM: $2=$1+1" 'iterate)
                                    ("| 0 |   |\n#+TBLFM: @1$1=1+@1$1" 'iterate)
                                    ("| 1 | 2 |\n#+TBLFM: $1=$2+1::$2=$1+1" 'iterate)
                                    ("| 1 |   |\n#+TBLFM: $2=$1+$9" 'iterate))

(test-org-table-loeb-parity--define I05 "Cycles advance one sweep per pass."
                                    "| 1 | 2 |\n#+TBLFM: $1=$2+1::$2=$1+1"
                                    "| 1 | 2 |\n#+TBLFM: @1$1=@1$2::@1$2=@1$1"
                                    "| 1 | 2 | 3 |\n#+TBLFM: $1=$2+1::$2=$3+1::$3=$1+1"
                                    "| 1 |   |\n| 2 |   |\n#+TBLFM: $2=@1$2+@2$2+$1"
                                    "| 1 | 2 | 3 |   |\n#+TBLFM: $1=$2+1::$2=$1+1::$4=$1+$2+$3")

(ert-deftest test-org-table-loeb-parity/I06 ()
  "Commands acting on all tables of a buffer."
  (let ((text "#+NAME: a\n| 1 |   |\n#+TBLFM: $2=$1+remote(b, @1$2)\n\n#+NAME: b\n| 2 |   |\n#+TBLFM: $2=$1*3\n"))
    (dolist (command '(org-table-recalculate-buffer-tables
                       org-table-iterate-buffer-tables))
      (let ((results
             (mapcar
              (lambda (engine)
                (org-table-loeb-install)
                (org-test-with-temp-text text
                                         (let ((org-table-formula-engine engine)
                                               (inhibit-message t))
                                           (funcall command)
                                           (buffer-string))))
              '(classic loeb))))
        (should (equal (car results) (cadr results)))
        (should (string-match-p "| 2 | 6 |" (cadr results)))))))

;;;; 12. Commands, return values and buffer effects

(ert-deftest test-org-table-loeb-parity/U01 ()
  "Return value of `org-table-recalculate'."
  (dolist (text '("| 1 |   |\n#+TBLFM: $2=$1+1" "| 1 |   |\n"))
    (dolist (all '(all t (4) iterate))
      (dolist (noalign '(nil t))
        (let ((values (test-org-table-loeb-parity--with-engines
                       text
                       (lambda ()
                         (and (org-table-recalculate all noalign) t)))))
          (should (equal (car values) (cadr values))))))))

(ert-deftest test-org-table-loeb-parity/U02 ()
  "Alignment after recalculation, and NOALIGN."
  (dolist (noalign '(nil t))
    (let ((values (test-org-table-loeb-parity--with-engines
                   "| 1 | |\n|---+--|\n| 22 |  |\n| 333 |  x |\n#+TBLFM: $2=$1*1000"
                   (lambda ()
                     (org-table-recalculate 'all noalign)
                     (buffer-string)))))
      (should (equal (car values) (cadr values)))))
  (should (equal (cadr (test-org-table-loeb-parity--with-engines
                        "| 1 | |\n| 22 |  |\n#+TBLFM: $2=$1*1000"
                        (lambda () (org-table-recalculate 'all)
                          (buffer-string))))
                 "|  1 |  1000 |\n| 22 | 22000 |\n#+TBLFM: $2=$1*1000")))

(ert-deftest test-org-table-loeb-parity/U03 ()
  "Point stays in its field."
  (let ((values (test-org-table-loeb-parity--with-engines
                 "| 1 |   | a |\n| 22 |   | b |\n#+TBLFM: $2=$1*1000"
                 (lambda ()
                   (search-forward "b")
                   (org-table-recalculate 'all)
                   (list (org-table-current-dline)
                         (org-table-current-column)
                         (point))))))
    (should (equal (car values) (cadr values)))
    (should (equal (seq-take (cadr values) 2) '(2 3)))))

(ert-deftest test-org-table-loeb-parity/U04 ()
  "Shrunk columns stay shrunk."
  (let ((values (test-org-table-loeb-parity--with-engines
                 "| <3>     |   |\n| abcdefg |   |\n| hijklmn |   |\n#+TBLFM: $2=@#"
                 (lambda ()
                   (search-forward "abc")
                   (org-table-toggle-column-width)
                   (org-table-recalculate 'all)
                   (list (org-table--list-shrunk-columns)
                         (buffer-string))))))
    (should (equal (car values) (cadr values)))
    (should (equal (car (cadr values)) '(1)))))

(ert-deftest test-org-table-loeb-parity/U05 ()
  "`org-table-calc-current-TBLFM'."
  (let ((values (test-org-table-loeb-parity--with-engines
                 "| 1 |   |\n#+TBLFM: $2=$1+1\n#+TBLFM: $2=$1+5\n"
                 (lambda ()
                   (goto-char (point-max))
                   (forward-line -1)
                   (org-table-calc-current-TBLFM)
                   (buffer-string)))))
    (should (equal (car values) (cadr values)))
    (should (string-prefix-p "| 1 | 6 |" (cadr values)))))

(test-org-table-loeb-parity--define U06 "A table without formulas."
                                    "| 1 |   |\n| 22 | x |\n"
                                    "| 1 |   |\n#+TBLFM: \n"
                                    ("| 1 |   |\n| 22 | x |\n" 'iterate))

(test-org-table-loeb-parity--define U07
                                    "An error stops the pass; fields computed before it are stored."
                                    "| 1 |   |\n| 2 |   |\n| 3 |   |\n#+TBLFM: $2=@-1$1+1"
                                    (:strict "| 1 |   |   |\n| 2 |   |   |\n#+TBLFM: $2=$1+1::$3=@+1$2")
                                    (:strict "| 1 |   |   |\n| 2 |   |   |\n#+TBLFM: $2=$1+1::@1$3=$9::@2$3=5")
                                    (:strict "| 1 |   |   |\n| 2 |   |   |\n#+TBLFM: @1$2=1::@1$3=remote(nowhere, @1$1)::@2$2=2"))

(ert-deftest test-org-table-loeb-parity/U08 ()
  "The formula debugger shows every evaluation."
  (let (shown)
    (cl-letf (((symbol-function 'y-or-n-p)
               (lambda (&rest _)
                 (push (with-current-buffer "*Substitution History*"
                         (buffer-string))
                       shown)
                 t)))
      (let ((values (test-org-table-loeb-parity--with-engines
                     "| 1 |   |\n| 2 |   |\n#+TBLFM: $2=$1+1;%.1f"
                     (lambda ()
                       (setq org-table-formula-debug t)
                       (setq shown nil)
                       (save-window-excursion
                         (org-table-recalculate 'all))
                       (list (buffer-string) (length shown)
                             (cl-every (lambda (s)
                                         (string-match-p
                                          "Result: [23]\nFormat: %.1f\nFinal:  [23].0"
                                          s))
                                       shown))))))
        (should (equal (car values) (cadr values)))
        (should (equal (cdr (cadr values)) '(2 t))))))
  ;; Aborting leaves an error.
  (cl-letf (((symbol-function 'y-or-n-p) #'ignore))
    (should-error
     (org-test-with-temp-text "| 1 |   |\n#+TBLFM: $2=$1+1"
                              (let ((org-table-formula-engine 'loeb)
                                    (org-table-formula-debug t))
                                (org-table-loeb-install)
                                (save-window-excursion (org-table-recalculate 'all))))
     :type 'user-error)))

(ert-deftest test-org-table-loeb-parity/U09 ()
  "Recalculating one line uses the classic engine."
  (let ((calls 0))
    (cl-letf* ((orig (symbol-function 'org-table-loeb--recalculate-table))
               ((symbol-function 'org-table-loeb--recalculate-table)
                (lambda (&rest args) (cl-incf calls) (apply orig args))))
      (let ((values (test-org-table-loeb-parity--with-engines
                     "| 1 |   |\n| 2 |   |\n#+TBLFM: $2=$1+1"
                     (lambda ()
                       (org-table-recalculate)
                       (buffer-string)))))
        (should (equal (car values) (cadr values)))
        (should (equal (cadr values)
                       "| 1 | 2 |\n| 2 |   |\n#+TBLFM: $2=$1+1"))
        (should (= calls 0))))))

(test-org-table-loeb-parity--define U10 "Other fields keep their text."
                                    "| *bold* | [[https://orgmode.org][link]] | a\\vert{}b |   |\n| =code= | <2026-01-01 Thu> | 1,5 |   |\n#+TBLFM: $4=@#"
                                    "| <l5> | <r> |   |\n| abcdefgh | 1 |   |\n#+TBLFM: $3=$2+1")

(ert-deftest test-org-table-loeb-parity/U11 ()
  "Tables in `orgtbl-mode' buffers."
  (let ((values
         (mapcar
          (lambda (engine)
            (org-table-loeb-install)
            (with-temp-buffer
              (text-mode)
              (orgtbl-mode 1)
              (insert "Some text.\n\n| 1 |   |\n| 2 |   |\n#+TBLFM: $2=$1*3\n\nMore.\n")
              (goto-char (point-min))
              (search-forward "| 1")
              (let ((org-table-formula-engine engine)
                    (inhibit-message t))
                ;; Aligning fontifies, which fails in a temporary
                ;; buffer in batch mode with either engine.
                (org-table-recalculate 'all t))
              (buffer-string)))
          '(classic loeb))))
    (should (equal (car values) (cadr values)))
    (should (string-match-p "| 2 | 6 |" (cadr values)))))

;;;; 13. Idioms from the field

(test-org-table-loeb-parity--define Q01 "Column total, Stack Overflow 6688075."
                                    "| a | 1 | 10 |\n| b | 2 | 20 |\n| c | 3 | 30 |\n|   |   |    |\n#+TBLFM: @>$3=vsum(@2..@-1)"
                                    "| h | h | h |\n|---+---+---|\n| b | 2 | 20 |\n| c | 3 | 30 |\n|---+---+---|\n|   |   |    |\n#+TBLFM: @>$3=vsum(@2..@-1)::@>$2=vsum(@I..@II)")

(test-org-table-loeb-parity--define Q02 "Other column totals."
                                    "| 1 |\n| 2 |\n| 3 |\n|   |\n#+TBLFM: @>$1=vsum(@1..@-1)"
                                    "| h | h |\n|---+---|\n| a | 2 |\n| b | 3 |\n|---+---|\n| t |   |\n#+TBLFM: @>$2=vsum(@I..@II)"
                                    "| a | 2 |\n| b | 3 |\n| t |   |\n#+TBLFM: @>$2=vsum(@0..@-1)")

(test-org-table-loeb-parity--define Q03 "Totals as column formulas."
                                    "| h | 1 | 10 |    |\n|---+---+----+----|\n| b | 2 | 20 |    |\n| c | 3 | 30 |    |\n#+TBLFM: $3=vmean(@2..@-1)::$4=vsum(@2..@-1)"
                                    "| a | 2 |\n| b | 3 |\n| t |   |\n#+TBLFM: @3$2=vsum(@2..@-1)")

(test-org-table-loeb-parity--define Q04 "Emacs Stack Exchange 51303."
                                    (:strict "| h | h | 2019 | 2020 | 2021 |\n|---+---+------+------+------|\n| a | x |   10 |   20 |   30 |\n| b | y |    5 |   15 |   45 |\n|---+---+------+------+------|\n| sum |  |      |      |      |\n| diff |  |     |      |      |\n| pct |  |      |      |      |\n#+TBLFM: @>>>$3..@>>>$> = vsum(@I..II) :: @>>$4..@>>$> = @-1 - @-1$-1 :: @>$4..@>$> = (@-1 / @-2$-1)*100;f1"))

(test-org-table-loeb-parity--define Q05 "Emacs Stack Exchange 70688."
                                    "| h | a | b |\n|---+---+---|\n| x | 10 |   |\n| y | 25 |   |\n| z | 45 |   |\n#+TBLFM: @3$>..@>$> = $-1 - @-1$-1"
                                    "| h | a | b |\n| x | 10 |   |\n| y | 25 |   |\n| z | 45 |   |\n#+TBLFM: @2$>..@>$> = $-1 - @-1$-1")

(test-org-table-loeb-parity--define Q06 "Row numbering from the Worg FAQ."
                                    (:strict "| n | x |\n|---+---|\n|   | a |\n|   | b |\n|   | c |\n|   | d |\n#+TBLFM: $1=@-1 + 1::@2$1=1")
                                    (:strict "| n | x |\n|---+---|\n|   | a |\n|   | b |\n|   | c |\n|   | d |\n#+TBLFM: $1=@-1 + 1::@2$1=1" 'iterate)
                                    "| n | x |\n|---+---|\n|   | a |\n|   | b |\n#+TBLFM: @2$1=1")

(test-org-table-loeb-parity--define Q07 "The Worg spreadsheet tutorial."
                                    (:strict "| Student  | Maths | Physics | Mean |\n|----------+-------+---------+------|\n| Bertrand |    13 |       9 |      |\n| Henri    |    15 |      14 |      |\n| Arnold   |    17 |      13 |      |\n|----------+-------+---------+------|\n| Means    |       |         |      |\n#+TBLFM: $4=vmean($2..$3)::@5$2=vmean(@2$2..@4$2)::@5$3=vmean(@2$3..@4$3)")
                                    "| Student  | Maths | Physics | Mean |\n|----------+-------+---------+------|\n| Bertrand |    13 |       9 |      |\n#+TBLFM: @2$4=vmean($2..$3)")

(ert-deftest test-org-table-loeb-parity/Q08 ()
  "The Lisp formula of the Worg spreadsheet tutorial."
  (let ((org-table-formula-constants '(("pi" . "3.14159265358979"))))
    (test-org-table-loeb-parity--strict
     "| Student  | Maths | Physics | Mean | Pi |\n|----------+-------+---------+------+----|\n| Bertrand |    13 |       9 |      |    |\n| Henri    |    15 |      14 |      |    |\n#+TBLFM: $4=vmean($2..$3)::$5='(substring (number-to-string $pi) (round $4) (1+ (round $4)));N")))

(test-org-table-loeb-parity--define Q09 "The Worg Lisp formula tutorial."
                                    "| First | Last | Maths | French |   |\n|-------+------+-------+--------+---|\n| Jon   | Doe  |    12 |   16.5 |   |\n| Ann   | Lee  |    14 |      8 |   |\n#+TBLFM: $5='(concat \"$1\" \": \" (number-to-string (/ (+ $3 $4) 2)));L"
                                    "| First | Last | Maths | French |   |\n|-------+------+-------+--------+---|\n| Jon   | Doe  |    12 |   16.5 |   |\n#+TBLFM: $5='(concat $1 \": \" (number-to-string (/ (+ (string-to-number $3) (string-to-number $4)) 2)))"
                                    "| First | Last | Maths | French |   |\n|-------+------+-------+--------+---|\n| Jon   | Doe  |    12 |   16.5 |   |\n#+TBLFM: $5='(/ (+ $3 $4) 2);N"
                                    "| First | Last | Maths | French |   |\n|-------+------+-------+--------+---|\n| Jon   | Doe  |    12 |   16.5 |   |\n#+TBLFM: $5='(concat \"$1\" \": \" (number-to-string (/ (+ $3 $4) 2)));N"
                                    "| Jon | Doe |   |\n#+TBLFM: $3='(concat $1 \".\" $2 \"@emacs.edu\")")

(test-org-table-loeb-parity--define Q10 "Ranges in Lisp, Worg tutorial."
                                    "| a | b |   |\n| c | a |   |\n| d | e |   |\n#+TBLFM: @1$3='(mapconcat 'identity (delete-dups (list @1$1..@>$1 @1$2..@>$2)) \" \")"
                                    "| h | h | h |\n| a | b |   |\n| c | a |   |\n| d | e |   |\n| f | g |   |\n#+TBLFM: @2$3='(mapconcat 'identity (list @2$1..@5$1) \" \")")

(test-org-table-loeb-parity--define Q11 "Lookups in a remote table, Worg."
                                    (:strict "#+NAME: rates\n| h | cur | rate |\n|---+-----+------|\n|   | EUR | 1.1  |\n|   | GBP | 1.3  |\n\n| item | n | amount | cur | rate | usd |\n|------+---+--------+-----+------+-----|\n| a    | 1 |    100 | EUR |      |     |\n| b    | 2 |    200 | GBP |      |     |\n| c    | 3 |     50 | EUR |      |     |\n#+TBLFM: $5='(org-lookup-first $4 '(remote(rates,@2$2..@>$2)) '(remote(rates,@2$3..@>$3)))::$6=$5*$3")
                                    "#+NAME: grade-boundaries\n| lower | grade |\n|-------+-------|\n|     0 | F     |\n|    50 | C     |\n|    80 | A     |\n\n| who | marks | grade |\n|-----+-------+-------|\n| x   |    30 |       |\n| y   |    85 |       |\n| z   |    50 |       |\n#+TBLFM: $3='(org-lookup-last $2 '(remote(grade-boundaries,@2$1..@>$1)) '(remote(grade-boundaries,@2$2..@>$2)) '>=);L")

(test-org-table-loeb-parity--define Q12 "Counting with org-lookup-all, Worg."
                                    "| who | a | b |\n|-----+---+---|\n| x   | 1 |   |\n| y   |   | 2 |\n| z   |   |   |\n|-----+---+---|\n| n   |   |   |\n#+TBLFM: @>$3='(length(org-lookup-all \"\" '(@2$2..@-1$3) nil));E"
                                    "| who | v | rank |\n|-----+---+------|\n| x   | 5 |      |\n| y   | 9 |      |\n| z   | 2 |      |\n#+TBLFM: $3='(+ 1 (length (org-lookup-all $2 '(@2$2..@>$2) nil '<)));N")

(test-org-table-loeb-parity--define Q13 "Date arithmetic, Worg hacks."
                                    "| Start Date |   End Date | Duration |\n|------------+------------+----------|\n| 2004.08.07 | 2005.07.08 |          |\n#+TBLFM: $3=(date(<$2>)-date(<$1>))"
                                    "| Start | End | Days |\n|-------+-----+------|\n| [2026-01-01 Thu] | [2026-03-01 Sun] |   |\n#+TBLFM: $3=$2-$1")

(test-org-table-loeb-parity--define Q14 "Field coordinates, Worg hacks."
                                    "| year | quote | 1 a | 2 a | 3 a | 4 a |\n|------+-------+-----+-----+-----+-----|\n| 2005 |    10 |     |     |     |     |\n| 2006 |    12 |     |     |     |     |\n| 2007 |    14 |     |     |     |     |\n| 2008 |    16 |     |     |     |     |\n| 2009 |    18 |     |     |     |     |\n#+TBLFM: @I$3..@>$>=if(@# >= $#, ($2 / subscr(@-I$2..@+I$2, @# + 1 - $#)) ^ (1 / ($# - 2)) - 1, string(\"\")) +.0; f-3"
                                    "| year | quote | 1 a | 2 a | 3 a | 4 a |\n|------+-------+-----+-----+-----+-----|\n| 2005 |    10 |     |     |     |     |\n| 2006 |    12 |     |     |     |     |\n| 2007 |    14 |     |     |     |     |\n| 2008 |    16 |     |     |     |     |\n| 2009 |    18 |     |     |     |     |\n#+TBLFM: @2$3..@>$>=if(@# >= $#, ($2 / subscr(@-I$2..@+I$2, @# + 1 - $#)) ^ (1 / ($# - 2)) - 1, string(\"\")) +.0; f-3")

(test-org-table-loeb-parity--define Q15 "Transposing a remote table, Worg hacks."
                                    "#+NAME: FOO\n| year | 2004 | 2005 | 2006 |\n|------+------+------+------|\n| min  |  401 |  501 |  601 |\n| avg  |  402 |  502 |  602 |\n| max  |  403 |  503 |  603 |\n\n|   |   |   |   |\n|   |   |   |   |\n|   |   |   |   |\n|   |   |   |   |\n#+TBLFM: @<$<..@>$> = remote(FOO, @$#$@#)"
                                    "#+NAME: FOO\n| a | 1 |\n| b | 2 |\n\n|   |   |   |\n|   |   |   |\n#+TBLFM: $3 = remote(FOO, @@#$2)::$1 = remote(FOO, @$#$@#)")

(test-org-table-loeb-parity--define Q16 "The grade table of the manual."
                                    (:strict "|---+---------+--------+--------+--------+-------+------|\n|   | Student | Prob 1 | Prob 2 | Prob 3 | Total | Note |\n|---+---------+--------+--------+--------+-------+------|\n| ! |         |     P1 |     P2 |     P3 |   Tot |      |\n| # | Maximum |     10 |     15 |     25 |       |      |\n| ^ |         |     m1 |     m2 |     m3 |    mt |      |\n|---+---------+--------+--------+--------+-------+------|\n| # | Peter   |     10 |      8 |     23 |       |      |\n| # | Sam     |      2 |      4 |      3 |       |      |\n|---+---------+--------+--------+--------+-------+------|\n|   | Average |        |        |        |       |      |\n| ^ |         |        |        |        |    at |      |\n| $ | max=50  |        |        |        |       |      |\n|---+---------+--------+--------+--------+-------+------|\n#+TBLFM: $6=vsum($P1..$P3)::$7=10*$Tot/$max;%.1f::$at=vmean(@-II..@-I);%.1f")
                                    (:strict "|---+---------+--------+--------+--------+-------+------|\n|   | Student | Prob 1 | Prob 2 | Prob 3 | Total | Note |\n|---+---------+--------+--------+--------+-------+------|\n| ! |         |     P1 |     P2 |     P3 |   Tot |      |\n| # | Maximum |     10 |     15 |     25 |       |      |\n| ^ |         |     m1 |     m2 |     m3 |    mt |      |\n|---+---------+--------+--------+--------+-------+------|\n| # | Peter   |     10 |      8 |     23 |       |      |\n| # | Sam     |      2 |      4 |      3 |       |      |\n|---+---------+--------+--------+--------+-------+------|\n|   | Average |        |        |        |       |      |\n| ^ |         |        |        |        |    at |      |\n| $ | max=50  |        |        |        |       |      |\n|---+---------+--------+--------+--------+-------+------|\n#+TBLFM: $6=vsum($P1..$P3)::$7=10*$Tot/$max;%.1f::$at=vmean(@-II..@-I);%.1f" 'iterate))

(test-org-table-loeb-parity--define Q17 "The Taylor table of the manual."
                                    "|---+-------------+---+-----+--------|\n|   | Func        | n | x   | Result |\n|---+-------------+---+-----+--------|\n| # | exp(x)      | 1 | x   |        |\n| # | exp(x)      | 2 | x   |        |\n| # | exp(x)      | 3 | x   |        |\n| # | x^2+sqrt(x) | 2 | x=0 |        |\n| # | x^2+sqrt(x) | 2 | x=1 |        |\n| * | tan(x)      | 3 | x   |        |\n|---+-------------+---+-----+--------|\n#+TBLFM: $5=taylor($2,$4,$3);n3")

(test-org-table-loeb-parity--define Q18 "The duration table of the manual."
                                    "|  Task 1 |   Task 2 |    Total |\n|---------+----------+----------|\n|    2:12 |     1:47 |          |\n|    2:12 |     1:47 |          |\n| 3:02:20 | -2:07:00 |          |\n#+TBLFM: @2$3=$1+$2;T::@3$3=$1+$2;U::@4$3=$1+$2;t"
                                    "| Task 1 | Task 2 |   Total |\n|--------+--------+---------|\n|  35:00 |  35:00 |         |\n#+TBLFM: @2$3=$1+$2;T")

(test-org-table-loeb-parity--define Q19 "The Calc examples of the manual."
                                    "| 3 | 4 |   |   |   |   |\n#+TBLFM: $3=$1+$2::$4=$1+$2;%.2f::$5=exp($2)+exp($1)::$6=($2-32)*5/9"
                                    "| 30 |   |   |   |\n#+TBLFM: $2=tan($1);Dp3s1::$3=sin($1);Dp3%.1e::$4=$0;%.1f"
                                    "| 1 | 2 |   | 4 | 5 |   | 7 |   |   |\n#+TBLFM: $8=vmean($2..$7)::$9=vmean($2..$7);EN"
                                    "| 1 | 2 | x^2 |   |\n#+TBLFM: $4=taylor($3,x=7,2)"
                                    "| 15 |   |\n| 25 |   |\n#+TBLFM: $2=if($1 < 20, teen, string(\"\"))")

(test-org-table-loeb-parity--define Q20 "Mean of a range unless a field is empty."
                                    "| 1 | 2 | 3 | 4 | 5 | 6 | 7 |   |\n| 1 | 2 |   | 4 | 5 | 6 | 7 |   |\n#+TBLFM: $8=if(typeof(vmean($1..$7)) == 12, string(\"\"), vmean($1..$7)); E"
                                    "| 1 | 2 | 3 | 4 | 5 | 6 | 7 |   |\n|   |   |   |   |   |   |   |   |\n#+TBLFM: $8=if(\"$1..$7\" == \"[]\", string(\"\"), vmean($1..$7))")

(provide 'test-org-table-loeb-parity)

;;; test-org-table-loeb-parity.el ends here
