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

(provide 'test-org-table-loeb-parity)

;;; test-org-table-loeb-parity.el ends here
