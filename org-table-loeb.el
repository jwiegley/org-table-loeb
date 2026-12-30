;;; org-table-loeb.el --- Loeb-based table calculation engine -*- lexical-binding: t; -*-

;; Copyright (C) 2025-2026 Free Software Foundation, Inc.

;; Author: John Wiegley <johnw@gnu.org>
;; Keywords: outlines, hypermedia, calendar, text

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

;; This file implements a Loeb-based calculation engine for Org tables.
;;
;; The classic engine in org-table.el walks the table and evaluates
;; each formula against the text that is in the buffer at that moment.
;; A formula that reads a field computed later in the walk sees the
;; value of the previous recalculation, which is why such tables need
;; `org-table-iterate'.
;;
;; This engine evaluates a whole-table recalculation differently:
;;
;; 1. The table and its formulas are turned into a matrix in which
;;    each field with a formula is a closure from the final matrix
;;    to the value of the field.
;; 2. The dependency graph of these fields is built by running the
;;    reference substitution of every formula once, recording the
;;    fields it reads.
;; 3. Tarjan's algorithm splits the graph into strongly connected
;;    components.  A component with several fields, or a field
;;    reading itself, is a circular reference.
;; 4. The loeb combinator ties the matrix to itself: each closure
;;    becomes a thunk that receives the matrix of thunks.  Forcing
;;    a thunk forces the thunks of the fields it reads, so that
;;    a field outside a cycle is computed once, from the final values
;;    of the fields it reads, whatever the order of the formulas.
;; 5. Fields in a cycle cannot have such a value.  They are computed
;;    like the classic engine computes them: one sweep, in the order
;;    of the classic engine, where a field reads the previous value
;;    of the fields of its cycle which come later in that order, and
;;    of itself.  `org-table-iterate' repeats the sweep until the
;;    table is stable.
;;
;; Reference syntax, mode flags, Calc and Lisp evaluation and result
;; formatting follow `org-table-eval-formula' step by step and use the
;; same helper functions, so that both engines produce the same field
;; for the same substituted formula.
;;
;; As a result, when no formula reads a field computed later, one
;; recalculation gives the same table with both engines.  When some
;; formula does, and the dependencies have no cycle, one recalculation
;; with this engine gives the table that the classic engine reaches
;; by iterating.
;;
;; See: https://github.com/quchen/articles/blob/master/loeb-moeb.md

;;; Code:

(require 'org-macs)
(org-assert-version)

(require 'cl-lib)
(require 'thunk)
(require 'org-compat)
(require 'org-fold-core)
(require 'org-table)
;; Timestamp regexps and functions, also when no Org buffer exists yet.
(require 'org)

(declare-function calc-eval "calc" (str &optional separator &rest args))
(declare-function org-at-table-p "org" (&optional table-type))
(declare-function org-time-stamp-format "org"
                  (&optional with-time inactive custom))
(declare-function org-time-string-to-time "org" (s))
(declare-function org-fit-window-to-buffer "org-macs"
                  (&optional window max-height min-height shrink-only))

(defvar org-ts-regexp)
(defvar org-ts-regexp-inactive)
(defvar org-recalc-commands)

;;; Customization

(defgroup org-table-loeb nil
  "Löb-based lazy evaluation engine for Org table formulas."
  :group 'org-table
  :prefix "org-table-loeb-")

(defcustom org-table-formula-engine 'loeb
  "The engine to use for recalculating a whole table.
Possible values are:

`classic'  The engine of `org-table-recalculate'.  It evaluates the
           formulas field by field against the current text of the
           table.
`loeb'     The Löb-based engine.  It resolves the dependencies
           between fields, so that a field which is not part of
           a circular reference is computed once, from the final
           values of the fields it reads.

The variable has an effect once `org-table-loeb-install' has been
called.  Recalculating a single line always uses the classic engine."
  :group 'org-table-loeb
  :package-version '(Org . "10.0")
  :type '(choice
          (const :tag "Classic engine" classic)
          (const :tag "Löb-based engine" loeb))
  :safe (lambda (value) (memq value '(classic loeb))))

(defcustom org-table-loeb-allow-cycles t
  "Non-nil means formulas may depend on their own result.
With a non-nil value, the fields of a circular reference are computed
like the classic engine computes them: once per recalculation, each
from the previous value of the fields which the classic engine
computes after it.  Use `org-table-iterate' to repeat this until the
table is stable.

When nil, a circular reference signals an error naming the fields
involved.  This includes a formula reading its own field, as in
\"$3=$3+1\".

See also `org-table-loeb-show-cycles'."
  :group 'org-table-loeb
  :package-version '(Org . "10.0")
  :type 'boolean
  :safe #'booleanp)

(defcustom org-table-loeb-resolve-forward-references t
  "Non-nil means a formula reads the new value of fields computed later.
The classic engine computes fields in a fixed order: column formulas
line by line, then field formulas.  A formula reading a field which
comes later in that order gets the value from the previous
recalculation, and the table has to be recalculated again, or
iterated, to become consistent.

With a non-nil value, the loeb engine computes such a field first, so
that one recalculation is enough.  When nil, it reads the previous
value like the classic engine, and one recalculation gives exactly
the table which one recalculation with the classic engine gives.

Fields in a circular reference are not affected by this variable,
see `org-table-loeb-allow-cycles'."
  :group 'org-table-loeb
  :package-version '(Org . "10.0")
  :type 'boolean
  :safe #'booleanp)

(defvar org-table-loeb--debug-log nil
  "List of debug entries collected during formula evaluation.
Each entry is a plist with keys :order, :cell, :orig, :names, :refs,
:subst, :result, :format, and :final.")

(defconst org-table-loeb--max-substitutions 5000
  "Maximum number of reference substitutions in one formula.
The classic engine substitutes references in a formula until none is
left, and scans the text it inserts again.  A field whose text looks
like a reference to itself makes this loop endless.  This engine gives
up with an error after this many substitutions.")

;;; The loeb combinator

(defun org-table-loeb--loeb (fs fmap)
  "Tie the knot of the structure FS of closures.
FMAP is called with a function and FS, and must return a structure
shaped like FS in which each closure has been replaced with the
result of calling the function on it.

Each closure in FS takes one argument, the result of this function,
which is FS with each closure replaced with a thunk for its value.
Forcing a thunk with `thunk-force' calls its closure once and
remembers the value."
  (letrec ((go (funcall fmap
                        (lambda (f) (thunk-delay (funcall f go)))
                        fs)))
    go))

(defun org-table-loeb--matrix* (fs)
  "Apply loeb to a 2D matrix FS of closures, returning thunked matrix.
Each closure in FS should accept a single argument: the final matrix.
Returns a matrix where each cell is a thunk that, when forced, computes
the cell's value.

FS is a list of rows, where each row is either:
- The symbol `hline' (for horizontal separator lines)
- A list of closures, each of type (final-matrix -> value)"
  (org-table-loeb--loeb
   fs
   (lambda (fn rows)
     (mapcar (lambda (row)
               (if (eq row 'hline) 'hline (mapcar fn row)))
             rows))))

(defun org-table-loeb--matrix (fs)
  "Apply loeb to matrix FS and force all thunks.
Returns a matrix of computed values."
  (mapcar (lambda (row)
            (if (eq row 'hline)
                'hline
              (mapcar #'thunk-force row)))
          (org-table-loeb--matrix* fs)))

(defun org-table-loeb--get (row col matrix row-map)
  "Get value at ROW, COL from loeb'd MATRIX, forcing the thunk.
ROW and COL are 1-based logical indices (like Org table references).
ROW-MAP maps logical row numbers to matrix indices (0-based)."
  (let ((matrix-idx (gethash row row-map)))
    (if (null matrix-idx)
        (error "Cannot reference row %d (may be hline or out of bounds)" row)
      (let ((matrix-row (nth matrix-idx matrix)))
        (thunk-force (nth (1- col) matrix-row))))))

(defun org-table-loeb--vmap (fn lines)
  "Map FN over the closures in the vector of rows LINES.
A row is a vector of fields or the symbol `hline'.  A field which is
not a function is a constant and is left alone."
  (cl-map 'vector
          (lambda (row)
            (if (vectorp row)
                (cl-map 'vector
                        (lambda (field)
                          (if (functionp field) (funcall fn field) field))
                        row)
              row))
          lines))

;;; Strongly connected components

(defun org-table-loeb--tarjan-scc (graph nodes)
  "Find strongly connected components using Tarjan's algorithm.
GRAPH maps a node to the list of nodes it depends on.  It is an alist
of (NODE . NEIGHBORS), a hash table, or a function of one node.
NODES is the list of all nodes.

Return the list of components, each a list of nodes.  A component
comes after the components it depends on, so the result is
a topological order of the components.  A component with more than
one node, or a single node depending on itself, is a cycle.

The traversal keeps its own stack, so that a long chain of
dependencies does not exhaust `max-lisp-eval-depth'."
  (let* ((successors (cond ((functionp graph) graph)
                           ((hash-table-p graph)
                            (lambda (v) (gethash v graph)))
                           (t (lambda (v) (cdr (assoc v graph))))))
         (counter 0)
         (stack nil)
         (on-stack (make-hash-table :test 'equal))
         (indices (make-hash-table :test 'equal))
         (lowlinks (make-hash-table :test 'equal))
         (sccs nil))
    (dolist (root nodes)
      (unless (gethash root indices)
        ;; Each frame is (NODE . PENDING) where PENDING is the list of
        ;; successors still to visit, or `new' before the first visit.
        (let ((work (list (cons root 'new))))
          (while work
            (let* ((frame (car work))
                   (v (car frame)))
              (when (eq (cdr frame) 'new)
                (puthash v counter indices)
                (puthash v counter lowlinks)
                (cl-incf counter)
                (push v stack)
                (puthash v t on-stack)
                (setcdr frame (funcall successors v)))
              (let ((descended nil))
                (while (and (not descended) (cdr frame))
                  (let ((w (cadr frame)))
                    (setcdr frame (cddr frame))
                    (cond
                     ((not (gethash w indices))
                      (push (cons w 'new) work)
                      (setq descended t))
                     ((gethash w on-stack)
                      (puthash v (min (gethash v lowlinks)
                                      (gethash w indices))
                               lowlinks)))))
                (unless descended
                  ;; All successors of V are done.
                  (when (= (gethash v lowlinks) (gethash v indices))
                    (let (scc w)
                      (while (progn
                               (setq w (pop stack))
                               (remhash w on-stack)
                               (push w scc)
                               (not (equal w v))))
                      (push scc sccs)))
                  (pop work)
                  (when work
                    (let ((parent (caar work)))
                      (puthash parent
                               (min (gethash parent lowlinks)
                                    (gethash v lowlinks))
                               lowlinks))))))))))
    (nreverse sccs)))

(defun org-table-loeb--detect-cycles (deps)
  "Detect cycles in dependency graph DEPS.
DEPS is an alist of (NODE . NEIGHBORS).  Return the strongly
connected components which are cycles: those with more than one
node, and single nodes depending on themselves."
  (cl-remove-if
   (lambda (scc)
     (and (null (cdr scc))
          (not (member (car scc) (cdr (assoc (car scc) deps))))))
   (org-table-loeb--tarjan-scc deps (mapcar #'car deps))))

;;; Table representation

(cl-defstruct (org-table-loeb--table
               (:constructor org-table-loeb--make-table)
               (:copier nil))
  "A table being recalculated."
  (lines nil :documentation "Vector with one element per table line.
An element is the symbol `hline' or the vector of the fields of the
line, as strings.  The index of a line is its line number relative
to the beginning of the table, as in `org-table-dlines'.")
  (dline-numbers nil :documentation "Vector mapping a line index to
the number of data lines up to and including that line.")
  (remote-cache nil :documentation "Hash table of remote references
already resolved, keyed by (NAME . REFERENCE).")
  (goto nil :documentation "Function of a line index and a column
moving point to that field, or nil when there is no buffer.")
  (line-count 0 :documentation "Number of lines to which column
formulas apply.")
  (lengths nil :documentation "Vector of the number of fields of each
line before the formulas created any column."))

(defun org-table-loeb--table-from-lisp (table)
  "Return a table structure for TABLE.
TABLE is a list as returned by `org-table-to-lisp'."
  (let ((count 0))
    (org-table-loeb--make-table
     :lines (vconcat
             (mapcar (lambda (row)
                       (if (eq row 'hline) 'hline
                         (vconcat
                          (mapcar (lambda (field)
                                    (substring-no-properties (or field "")))
                                  row))))
                     table))
     :dline-numbers (vconcat
                     (mapcar (lambda (row)
                               (if (eq row 'hline) count (cl-incf count)))
                             table))
     :remote-cache (make-hash-table :test 'equal))))

(defun org-table-loeb--table-to-lisp (tbl)
  "Return the lines of TBL as a list like `org-table-to-lisp' does."
  (mapcar (lambda (row) (if (vectorp row) (append row nil) row))
          (org-table-loeb--table-lines tbl)))

(defsubst org-table-loeb--row-length (tbl line)
  "Return the number of fields in line LINE of TBL."
  (let ((row (aref (org-table-loeb--table-lines tbl) line)))
    (if (vectorp row) (length row) 0)))

(defun org-table-loeb--extend-row (tbl line column)
  "Make line LINE of TBL have at least COLUMN fields."
  (let* ((lines (org-table-loeb--table-lines tbl))
         (row (aref lines line)))
    (when (< (length row) column)
      (aset lines line
            (vconcat row (make-vector (- column (length row)) ""))))))

(defun org-table-loeb--old (tbl line column)
  "Return the current text of field COLUMN in line LINE of TBL.
Return nil when the line has no such field."
  (let ((row (aref (org-table-loeb--table-lines tbl) line)))
    (and (>= column 1) (<= column (length row))
         (aref row (1- column)))))

(defun org-table-loeb--analyze-lisp (table)
  "Analyze TABLE like `org-table-analyze' analyzes a table in a buffer.
TABLE is a list as returned by `org-table-to-lisp'.  Return a list
with the values for `org-table-dlines', `org-table-current-line-types',
`org-table-hlines', `org-table-current-ncol', `org-table-column-names',
`org-table-column-name-regexp', `org-table-local-parameters' and
`org-table-named-field-locations', in this order."
  (let ((rows (vconcat table))
        (name-re "\\`[a-zA-Z][_a-zA-Z0-9]*\\'")
        (line 0)
        dlines hlines types column-names parameters locations)
    (cl-flet ((mark (row) (and (consp row) (stringp (car row)) (car row))))
      ;; Column names.
      (let ((names (cl-find-if (lambda (row) (equal (mark row) "!")) table))
            (c 1))
        (dolist (name (cdr names))
          (cl-incf c)
          (when (string-match-p name-re name)
            (push (cons name (number-to-string c)) column-names))))
      (setq column-names (nreverse column-names))
      (dolist (row table)
        (if (eq row 'hline)
            (progn (push 'hline types) (push line hlines))
          (push 'dline types)
          (push line dlines)
          (pcase (mark row)
            ("$"
             (dolist (field (cdr row))
               (when (string-match
                      "\\`\\([a-zA-Z][_a-zA-Z0-9]*\\|%\\) *= *\\(.*\\)" field)
                 (push (cons (match-string 1 field) (match-string 2 field))
                       parameters))))
            ((and (or "_" "^") c)
             (let* ((other (+ line (if (equal c "_") 1 -1)))
                    (values (and (>= other 0) (< other (length rows))
                                 (aref rows other)))
                    (col 1))
               (when (consp values)
                 (cl-mapc (lambda (field value)
                            (cl-incf col)
                            (when (string-match-p name-re field)
                              (push (cons field value) parameters)
                              (push (list field other col) locations)))
                          (cdr row) (cdr values)))))))
        (cl-incf line)))
    (list (apply #'vector (cons nil (nreverse dlines)))
          (apply #'vector (nreverse (cons 'hline types)))
          (apply #'vector (cons nil (nreverse hlines)))
          (length (cl-find-if #'consp table))
          column-names
          (format "\\$\\(%s\\)\\>"
                  (regexp-opt (mapcar #'car column-names) t))
          parameters
          locations)))

;;; References

(defun org-table-loeb--data-line (tbl line step desc)
  "Return LINE if it is a data line of TBL, else the next one.
STEP is 1 to look below LINE and -1 to look above it.  DESC is the
reference being resolved, for the error signaled when there is no
such line.  The classic engine does not terminate in that case."
  (let* ((lines (org-table-loeb--table-lines tbl))
         (n (length lines)))
    (while (progn
             (when (or (< line 0) (>= line n))
               (user-error "Reference \"%s\" points to no table field" desc))
             (not (vectorp (aref lines line))))
      (setq line (+ line step)))
    line))

(defun org-table-loeb--range-column (spec column)
  "Return the column designated by SPEC for a formula in COLUMN.
SPEC is the text after the dollar sign of a column reference, or nil
when the reference has no column part."
  (if (or (not spec) (= (string-to-number spec) 0))
      column
    (+ (string-to-number spec)
       (if (memq (string-to-char spec) '(?- ?+)) column 0))))

(defun org-table-loeb--range (desc tbl line column get len
                                   &optional corners-only)
  "Return the value of reference DESC, as `org-table-get-range' does.
The reference is resolved for a formula in line LINE and column
COLUMN of TBL.  GET is called with a line index and a column and
returns the text of that field, or nil when the line has no such
field.  LEN is called with a line index and returns the number of
fields of that line.

Return a string for a reference to one field and a list of strings
for a range.  When CORNERS-ONLY is non-nil, return the list (LINE1
COLUMN1 LINE2 COLUMN2) of the corners of the range instead."
  (let ((desc (if (string-match-p "\\`\\$[0-9]+\\.\\.\\$[0-9]+\\'" desc)
                  (replace-regexp-in-string "\\$" "@0$" desc)
                desc)))
    (unless (string-match org-table-range-regexp desc)
      (user-error "Invalid table range specifier `%s'" desc))
    (let* ((rangep (match-end 3))
           (row1 (and (match-end 1) (match-string 1 desc)))
           (col1 (and (match-end 2) (substring (match-string 2 desc) 1)))
           (row2 (and (match-end 4) (match-string 4 desc)))
           (col2 (and (match-end 5) (substring (match-string 5 desc) 1)))
           (r1 (or (and (org-string-nw-p row1)
                        (org-table--descriptor-line row1 line))
                   line))
           (r2 (or (and (org-string-nw-p row2)
                        (org-table--descriptor-line row2 line))
                   line))
           (c1 (org-table-loeb--range-column col1 column))
           (c2 (org-table-loeb--range-column col2 column)))
      (if (and (not corners-only)
               (or (not rangep) (and (= r1 r2) (= c1 c2))))
          ;; Just one field.
          (or (funcall get (org-table-loeb--data-line tbl r1 1 desc) c1) "")
        (let ((first-row (min r1 r2))
              (last-row (max r1 r2))
              (first-column (min c1 c2))
              (last-column (max c1 c2)))
          (if corners-only
              (list first-row first-column last-row last-column)
            ;; The range starts at the first data line at or below its
            ;; first line and ends at the last data line at or above
            ;; its last line.
            (let* ((beg-line (org-table-loeb--data-line tbl first-row 1 desc))
                   (end-line (org-table-loeb--data-line tbl last-row -1 desc))
                   (beg-column first-column)
                   (end-column last-column))
              (when (> beg-line end-line)
                (cl-rotatef beg-line end-line)
                (cl-rotatef beg-column end-column))
              ;; Both corners must exist, see `org-table-copy-region'.
              (unless (and (<= 1 beg-column (funcall len beg-line))
                           (<= 1 end-column (funcall len end-line)))
                (user-error "Not in table data field"))
              (let ((lines (org-table-loeb--table-lines tbl))
                    (values nil))
                (cl-loop
                 for l from beg-line to end-line
                 when (vectorp (aref lines l))
                 do (cl-loop for c from first-column to last-column
                             do (push (or (funcall get l c) "") values)))
                (nreverse values)))))))))

(defun org-table-loeb--remote (tbl name reference)
  "Return the value of REFERENCE in the remote table NAME.
The value is looked up once per recalculation of TBL."
  (let* ((cache (org-table-loeb--table-remote-cache tbl))
         (key (cons name reference))
         (value (gethash key cache 'unknown)))
    (if (eq value 'unknown)
        (puthash key (org-table-get-remote-range name reference) cache)
      value)))

(defun org-table-loeb--remote-indirection (form tbl line column get len)
  "Replace indirect table names in the remote references of FORM.
This is `org-table-remote-reference-indirection' for a formula in
line LINE and column COLUMN of TBL, reading fields with GET and line
lengths with LEN."
  (replace-regexp-in-string
   "\\<remote([ \t]*\\([@$][^ \t,]+\\)[ \t]*,[ \t]*\\([^\n)]+\\))"
   (lambda (m)
     (save-match-data
       (let ((eq (org-table-formula-handle-first/last-rc (match-string 1 m))))
         (org-table-loeb--range
          (if (string-match-p "\\`\\$[0-9]+\\'" eq) (concat "@0" eq) eq)
          tbl line column get len))))
   form t t 1))

;;; Formulas

(cl-defstruct (org-table-loeb--spec
               (:constructor org-table-loeb--make-spec)
               (:copier nil))
  "A formula with its mode string parsed."
  (body nil :documentation "The formula without its mode string.")
  (orig nil :documentation "The formula as written, for the debugger.")
  (format nil :documentation "The `format' string for the result.")
  (calc-modes nil :documentation "Plist of Calc mode settings.")
  (numbers nil :documentation "Non-nil with the N, t, T and U flags.")
  (keep-empty nil :documentation "Non-nil with the E flag.")
  (lispp nil :documentation "Non-nil for a Lisp formula; the symbol
`literal' with the L flag.")
  (duration nil :documentation "Non-nil with the t, T and U flags.")
  (duration-format nil :documentation "The output format of durations."))

(defun org-table-loeb--parse-formula (formula)
  "Parse the mode string of FORMULA and return a formula spec.
FORMULA is the right-hand side of a formula in which names and
first/last references have been substituted.  This follows the
beginning of `org-table-eval-formula'."
  (let ((case-fold-search nil)
        (calc-modes (copy-sequence org-calc-default-modes))
        (orig (or (and (> (length formula) 1)
                       (get-text-property 1 :orig-formula formula))
                  "?"))
        fmt numbers keep-empty literal duration duration-format)
    (when (string-match "\\(.*\\);\\(.*\\)" formula)
      (setq fmt (concat (cdr (assoc "%" org-table-local-parameters))
                        (match-string-no-properties 2 formula)))
      (setq formula (match-string-no-properties 1 formula))
      (while (string-match "\\([pnfse]\\)\\(-?[0-9]+\\)" fmt)
        (let ((c (string-to-char (match-string 1 fmt)))
              (n (string-to-number (match-string 2 fmt))))
          (cl-case c
            (?p (setf (cl-getf calc-modes 'calc-internal-prec) n))
            (?n (setf (cl-getf calc-modes 'calc-float-format) (list 'float n)))
            (?f (setf (cl-getf calc-modes 'calc-float-format) (list 'fix n)))
            (?s (setf (cl-getf calc-modes 'calc-float-format) (list 'sci n)))
            (?e (setf (cl-getf calc-modes 'calc-float-format) (list 'eng n)))))
        (setq fmt (replace-match "" t t fmt)))
      (while (string-match "\\([tTUNLEDRFSu]\\)" fmt)
        (let ((c (string-to-char (match-string 1 fmt))))
          (cl-case c
            (?t (setq duration t numbers t
                      duration-format org-table-duration-custom-format))
            (?T (setq duration t numbers t duration-format nil))
            (?U (setq duration t numbers t duration-format 'hh:mm))
            (?N (setq numbers t))
            (?L (setq literal t))
            (?E (setq keep-empty t))
            (?D (setf (cl-getf calc-modes 'calc-angle-mode) 'deg))
            (?R (setf (cl-getf calc-modes 'calc-angle-mode) 'rad))
            (?F (setf (cl-getf calc-modes 'calc-prefer-frac) t))
            (?S (setf (cl-getf calc-modes 'calc-symbolic-mode) t))
            (?u (setf (cl-getf calc-modes 'calc-simplify-mode) 'units))))
        (setq fmt (replace-match "" t t fmt)))
      (unless (string-match "\\S-" fmt)
        (setq fmt nil)))
    (setq formula (org-table-formula-handle-first/last-rc formula))
    (org-table-loeb--make-spec
     :body formula
     :orig orig
     :format fmt
     :calc-modes calc-modes
     :numbers numbers
     :keep-empty keep-empty
     :lispp (and (> (length formula) 2)
                 (equal (substring formula 0 2) "'(")
                 (if literal 'literal t))
     :duration duration
     :duration-format duration-format)))

(defun org-table-loeb--duration-value (value)
  "Convert VALUE, a field or a list of fields, from durations to seconds."
  (if (listp value)
      (mapcar #'org-table-time-string-to-seconds value)
    (org-table-time-string-to-seconds value)))

(defun org-table-loeb--substitute (spec tbl line column get len)
  "Substitute the references of formula SPEC with field values.
The formula is evaluated for the field in line LINE and column
COLUMN of TBL.  GET is called with a line index and a column and
returns the text of that field, or nil when the line has no such
field.  LEN is called with a line index and returns the number of
fields of that line.

Return (FORM . FORM0) where FORM is the formula ready for evaluation
and FORM0 is the formula before the references to fields in the
current line were replaced, for the debugger.

This follows the substitution steps of `org-table-eval-formula', with
fields read through GET instead of from the buffer."
  (let* ((case-fold-search nil)
         (formula (org-table-loeb--spec-body spec))
         (form (copy-sequence formula))
         (lispp (org-table-loeb--spec-lispp spec))
         (keep-empty (org-table-loeb--spec-keep-empty spec))
         (numbers (org-table-loeb--spec-numbers spec))
         (duration (org-table-loeb--spec-duration spec))
         (nfields (funcall len line))
         (count 0)
         (step
          (lambda ()
            (when (> (cl-incf count) org-table-loeb--max-substitutions)
              (user-error "Spreadsheet error: endless reference in \"%s\""
                          formula))))
         ;; A field of the current line, as the classic engine finds
         ;; it in the list of fields it splits the line into.
         (field
          (lambda (n)
            (let ((x (funcall get line n)))
              (when x
                (when duration
                  (setq x (org-table-time-string-to-seconds x)))
                (when (and numbers (string-match-p "\\S-" x))
                  (setq x (number-to-string (string-to-number x)))))
              x)))
         form0)
    ;; Insert row and column number of formula result field.
    (while (string-match "[@$]#" form)
      (setq form
            (replace-match
             (format "%d"
                     (if (eq (aref form (match-beginning 0)) ?@)
                         (aref (org-table-loeb--table-dline-numbers tbl) line)
                       column))
             t t form)))
    ;; Check for old vertical references.
    (org-table--error-on-old-row-references form)
    ;; Insert remote references.
    (when (string-match-p "remote(" form)
      (setq form (org-table-loeb--remote-indirection
                  form tbl line column get len))
      (while (string-match
              "\\<remote([ \t]*\\([^,)]+\\)[ \t]*,[ \t]*\\([^\n)]+\\))" form)
        (funcall step)
        (setq form
              (replace-match
               (save-match-data
                 (org-table-make-reference
                  (let ((rmtrng (org-table-loeb--remote
                                 tbl (match-string 1 form)
                                 (match-string 2 form))))
                    (if duration
                        (org-table-loeb--duration-value rmtrng)
                      rmtrng))
                  keep-empty numbers lispp))
               t t form))))
    ;; Insert complex ranges.
    (while (and (string-match org-table-range-regexp form)
                (> (length (match-string 0 form)) 1))
      (funcall step)
      (let* ((formrg (save-match-data
                       (org-table-loeb--range
                        (match-string 0 form) tbl line column get len)))
             (formrpl (save-match-data
                        (org-table-make-reference
                         (if duration
                             (org-table-loeb--duration-value formrg)
                           formrg)
                         keep-empty numbers lispp))))
        (if (not (save-match-data
                   (string-match (regexp-quote form) formrpl)))
            (setq form (replace-match formrpl t t form))
          (user-error "Spreadsheet error: invalid reference \"%s\"" form))))
    ;; Insert simple ranges, i.e. included in the current row.
    (while (string-match
            "\\$\\(\\([-+]\\)?[0-9]+\\)\\.\\.\\$\\(\\([-+]\\)?[0-9]+\\)"
            form)
      (funcall step)
      (setq form
            (replace-match
             (save-match-data
               (org-table-make-reference
                (mapcar field
                        (cl-subseq
                         (number-sequence 1 nfields)
                         (+ (if (match-end 2) column 0)
                            (string-to-number (match-string 1 form))
                            -1)
                         (+ (if (match-end 4) column 0)
                            (string-to-number (match-string 3 form)))))
                keep-empty numbers lispp))
             t t form)))
    (setq form0 form)
    ;; Insert the references to fields in same row.
    (while (string-match "\\$\\(\\([-+]\\)?[0-9]+\\)" form)
      (funcall step)
      (let* ((n (+ (string-to-number (match-string 1 form))
                   (if (match-end 2) column 0)))
             (x (save-match-data
                  (funcall field (if (= n 0) column (max n 1)))))
             (formrpl (save-match-data
                        (org-table-make-reference
                         x keep-empty numbers lispp))))
        (when (or (not x)
                  (save-match-data
                    (string-match (regexp-quote formula) formrpl)))
          (user-error "Invalid field specifier \"%s\""
                      (match-string 0 form)))
        (setq form (replace-match formrpl t t form))))
    (cons form form0)))

(defun org-table-loeb--evaluate (spec form form0 tbl line column order)
  "Evaluate FORM, the formula SPEC with its references substituted.
The result goes to the field in line LINE and column COLUMN of TBL.
FORM0 and ORDER are recorded for the formula debugger.  Return the
text for the field.

This follows the evaluation steps of `org-table-eval-formula'."
  (let* ((case-fold-search nil)
         (fmt (org-table-loeb--spec-format spec))
         (duration (org-table-loeb--spec-duration spec))
         (duration-format (org-table-loeb--spec-duration-format spec))
         ev final)
    (if (org-table-loeb--spec-lispp spec)
        (let ((goto (org-table-loeb--table-goto tbl)))
          (setq ev (condition-case nil
                       (if goto
                           ;; A Lisp formula may look at the table
                           ;; around point.
                           (save-excursion
                             (funcall goto line column)
                             (eval (eval (read form))))
                         (eval (eval (read form))))
                     (error "#ERROR"))
                ev (if (numberp ev) (number-to-string ev) ev)
                ev (if duration
                       (org-table-time-seconds-to-string
                        (string-to-number ev) duration-format)
                     ev)))
      ;; Use <...> timestamps so that Calc can handle them.
      (setq form
            (replace-regexp-in-string org-ts-regexp-inactive "<\\1>" form))
      ;; Internationalize local timestamps by setting locale to "C".
      (setq form
            (replace-regexp-in-string
             org-ts-regexp
             (lambda (ts)
               (let ((system-time-locale "C"))
                 (format-time-string
                  (org-time-stamp-format
                   (string-match-p "[0-9]\\{1,2\\}:[0-9]\\{2\\}" ts))
                  (save-match-data (org-time-string-to-time ts)))))
             form t t))
      (setq ev (if (and duration
                        (string-match "^[0-9]+:[0-9]+\\(?::[0-9]+\\)?$" form))
                   form
                 (calc-eval
                  (cons form (org-table-loeb--spec-calc-modes spec))
                  (when (and (not (org-table-loeb--spec-keep-empty spec))
                             (org-table-loeb--spec-numbers spec))
                    'num)))
            ev (if (and duration (not (string-empty-p ev)))
                   (org-table-time-seconds-to-string
                    (if (string-match "^[0-9]+:[0-9]+\\(?::[0-9]+\\)?$" ev)
                        (string-to-number
                         (org-table-time-string-to-seconds ev))
                      (string-to-number ev))
                    duration-format)
                 ev)))
    (let ((result ev))
      (when (consp ev) (setq fmt nil ev "#ERROR"))
      (setq final
            (format org-table-formula-field-format
                    (cond
                     ((not (stringp ev)) ev)
                     (fmt (format fmt (string-to-number ev)))
                     ;; Replace any active time stamp in the result
                     ;; with an inactive one.
                     (t (replace-regexp-in-string org-ts-regexp "[\\1]" ev)))))
      (when org-table-formula-debug
        (push (list :order order
                    :cell (format "@%d$%d"
                                  (aref (org-table-loeb--table-dline-numbers
                                         tbl)
                                        line)
                                  column)
                    :orig (org-table-loeb--spec-orig spec)
                    :names (org-table-loeb--spec-body spec)
                    :refs form0
                    :subst form
                    :result result
                    :format (or fmt "NONE")
                    :final final)
              org-table-loeb--debug-log)))
    final))

(defun org-table-loeb--normalize (value)
  "Return the text of a field after VALUE has been stored in it.
This is VALUE as the classic engine reads it back from the buffer."
  (let ((s (if (stringp value) value (format "%s" value))))
    (when (string-match-p "\n" s)
      (setq s (replace-regexp-in-string
               "\n" " "
               (replace-regexp-in-string "\\(^\n+\\)\\|\\(\n+$\\)" "" s))))
    (org-trim s)))

;;; Formula targets

(defun org-table-loeb--parse-formulas (tblfm-string)
  "Parse TBLFM-STRING into an alist of (TARGET . FORMULA).
TBLFM-STRING is the text of a \"#+TBLFM:\" keyword.  The result has
the form of the value of `org-table-get-stored-formulas' and suits
`org-table-loeb-recalculate'."
  (let ((formulas nil))
    (dolist (string (org-split-string tblfm-string " *:: *"))
      (when (string-match
             "\\`\\(@[-+I<>0-9.$@]+\\|\\$\\([_a-zA-Z0-9]+\\|[<>]+\\)\\) *= *\\(.*[^ \t]\\)"
             string)
        (let ((m (match-string 1 string)))
          (push (cons (cond
                       ((not (match-end 2)) m)
                       ((string-match-p "\\`\\$\\([0-9]+\\|[<>]+\\)\\'" m) m)
                       (t (match-string 2 string)))
                      (match-string 3 string))
                formulas))))
    (nreverse formulas)))

(defun org-table-loeb--expand-lhs (equations tbl line)
  "Expand the range and row targets of the field formulas EQUATIONS.
This is `org-table-expand-lhs-ranges' for the table TBL.  LINE is
the line of point, which relative targets refer to."
  (let (res)
    (dolist (e equations (nreverse res))
      (let ((lhs (car e))
            (rhs (cdr e)))
        (cond
         ((string-match-p "\\`@[-+0-9]+\\$-?[0-9]+\\'" lhs)
          ;; This just refers to one fixed field.
          (push e res))
         ((string-match-p "\\`[a-zA-Z][_a-zA-Z0-9]*\\'" lhs)
          ;; This just refers to one fixed named field.
          (push e res))
         ((string-match-p "\\`@[0-9]+\\'" lhs)
          (dotimes (ic org-table-current-ncol)
            (push (cons (format "%s$%d" lhs (1+ ic)) rhs) res)))
         (t
          (let* ((range (org-table-loeb--range lhs tbl line 1 nil nil t))
                 (r1 (org-table-line-to-dline (nth 0 range)))
                 (c1 (nth 1 range))
                 (r2 (org-table-line-to-dline (nth 2 range) 'above))
                 (c2 (nth 3 range)))
            (cl-loop for ir from r1 to r2 do
                     (cl-loop for ic from c1 to c2 do
                              (push (cons (format "@%d$%d" ir ic) rhs)
                                    res))))))))))

(defun org-table-loeb--column-lines (tbl)
  "Return the lines of TBL which column formulas are applied to.
The value is (LINES . POINT-LINE) where LINES is the list of line
indices and POINT-LINE is the line where the classic engine leaves
point after applying the column formulas."
  (let* ((lines (org-table-loeb--table-lines tbl))
         (n (length lines))
         (first-field (lambda (l)
                        (let ((row (aref lines l)))
                          (and (vectorp row) (> (length row) 0)
                               (aref row 0)))))
         (marked (cl-loop for l below n
                          for f = (funcall first-field l)
                          thereis (and f (string-match-p
                                          "\\`[!$^_#*]\\'" f))))
         (beg
          (if marked 0
            ;; Skip the header: move to the first data line below the
            ;; first hline which follows a data line.
            (let* ((d (cl-position-if #'vectorp lines))
                   (h (and d (cl-position 'hline lines :start d)))
                   (d2 (and h (cl-position-if #'vectorp lines :start h))))
              (or d2 0))))
         (point-line (min beg (max 0 (1- n))))
         result)
    (cl-loop for l from beg below n
             for f = (funcall first-field l)
             when (and (vectorp (aref lines l))
                       (or (not marked)
                           (and f (string-match-p "\\`[#*]\\'" f))))
             do (setq point-line l)
             (unless (and f (string-match-p "\\`[_^!$/]\\'" f))
               (push l result)))
    (cons (nreverse result) point-line)))

(defun org-table-loeb--plan (tbl eqlist line)
  "Return the fields of TBL to compute for the formulas EQLIST.
EQLIST is an alist of (TARGET . FORMULA) as returned by
`org-table-get-stored-formulas'.  LINE is the line of point.

Return a list of (LINE COLUMN SPEC) in the order in which the classic
engine computes these fields.  An element (LINE COLUMN SPEC t) is
a formula which is evaluated without a field to store its result.
The list may end with an element
\(error . DATA) for an error which the classic engine signals at this
point of the recalculation.  The lines of TBL are extended with the
columns which the formulas create.

This follows the beginning of `org-table-recalculate', and assumes
that the variables set by `org-table-analyze' describe TBL."
  (let ((eqlist (sort (copy-sequence eqlist)
                      (lambda (a b) (string< (car a) (car b)))))
        (untouchable (make-hash-table :test 'equal))
        (seen (make-hash-table :test 'equal))
        eqlcol eqlfield targets plan)
    (setf (org-table-loeb--table-lengths tbl)
          (cl-map 'vector (lambda (row) (if (vectorp row) (length row) 0))
                  (org-table-loeb--table-lines tbl)))
    ;; Expand equations, then split the equation list between column
    ;; formulas and field formulas.
    (dolist (eq eqlist)
      (let* ((rhs (org-table-loeb--parse-formula
                   (org-table-formula-substitute-names
                    (org-table-formula-handle-first/last-rc (cdr eq)))))
             (old-lhs (car eq))
             (lhs
              (org-table-formula-handle-first/last-rc
               (cond
                ((string-match "\\`@-?I+" old-lhs)
                 (user-error "Can't assign to hline relative reference"))
                ((string-match "\\`\\$[<>]" old-lhs)
                 (let ((new (org-table-formula-handle-first/last-rc
                             old-lhs)))
                   (when (assoc new eqlist)
                     (user-error "\"%s=\" formula tries to overwrite \
existing formula for column %s"
                                 old-lhs
                                 new))
                   new))
                (t old-lhs)))))
        (if (string-match-p "\\`\\$[0-9]+\\'" lhs)
            (push (cons (string-to-number (substring lhs 1)) rhs) eqlcol)
          (push (cons lhs rhs) eqlfield))))
    (setq eqlcol (nreverse eqlcol))
    (setq eqlfield (org-table-loeb--expand-lhs (nreverse eqlfield) tbl line))
    ;; Locate the targets of field formulas.  They are untouchable for
    ;; column formulas.  Also check if several field/range formulas
    ;; try to set the same field.
    (dolist (eq eqlfield)
      (let* ((name (car eq))
             (location (assoc name org-table-named-field-locations))
             (eq-line (or (nth 1 location)
                          (and (string-match "\\`@\\([0-9]+\\)" name)
                               (aref org-table-dlines
                                     (string-to-number
                                      (match-string 1 name))))))
             (reference
              (if location
                  (format "@%d$%d"
                          (org-table-line-to-dline eq-line)
                          (nth 2 location))
                name))
             coordinates)
        (when (gethash reference seen)
          (user-error "Several field/range formulas try to set %s"
                      reference))
        (puthash reference t seen)
        (setq coordinates
              (cond
               (location (cdr location))
               ((string-match
                 "\\`@\\([1-9][0-9]*\\)\\$\\([1-9][0-9]*\\)\\'" name)
                (list eq-line (string-to-number (match-string 2 name))))
               (t (user-error "Unknown field: %s" name))))
        (unless (vectorp (aref (org-table-loeb--table-lines tbl)
                               (car coordinates)))
          (user-error "Unknown field: %s" name))
        (when (<= (nth 1 coordinates)
                  (org-table-loeb--row-length tbl (car coordinates)))
          (puthash (cons (car coordinates) (nth 1 coordinates)) t
                   untouchable))
        (push (list (car coordinates) (nth 1 coordinates) (cdr eq))
              targets)))
    (setq targets (nreverse targets))
    ;; The column formulas, line by line, skipping fields covered by
    ;; field formulas.
    (pcase-let ((`(,lines . ,point-line) (org-table-loeb--column-lines tbl)))
      (setf (org-table-loeb--table-line-count tbl) (length lines))
      (dolist (l lines)
        (dolist (entry eqlcol)
          (org-table-loeb--extend-row tbl l (car entry))
          (unless (gethash (cons l (car entry)) untouchable)
            (push (list l (car entry) (cdr entry)) plan))))
      ;; The field formulas.  The classic engine decides whether
      ;; a column may be created from the width of the line where
      ;; point is, which is the line of the previous target.
      (catch 'stop
        (dolist (target targets)
          (pcase-let ((`(,l ,column ,spec) target))
            (let* ((column-count
                    (if (vectorp (aref (org-table-loeb--table-lines tbl)
                                       point-line))
                        (org-table-loeb--row-length tbl point-line)
                      org-table-current-ncol))
                   (create
                    (condition-case err
                        (progn
                          (when (> column 1000)
                            (user-error "Formula column target too large"))
                          (and (> column column-count)
                               (or (eq org-table-formula-create-columns t)
                                   (and (eq org-table-formula-create-columns
                                            'warn)
                                        (progn
                                          (org-display-warning
                                           "Out-of-bounds formula added \
columns")
                                          t))
                                   (and (eq org-table-formula-create-columns
                                            'prompt)
                                        (yes-or-no-p
                                         "Out-of-bounds formula.  Add \
columns? "))
                                   (user-error
                                    "Missing columns in the table.  \
Aborting"))))
                      (user-error
                       (push (cons 'error err) plan)
                       (throw 'stop nil)))))
              (when create (org-table-loeb--extend-row tbl l column))
              ;; Without the permission to create it, a field beyond
              ;; the end of its line is not created.  The classic
              ;; engine evaluates its formula all the same, with
              ;; point after the last field, and drops the result.
              (let ((n (org-table-loeb--row-length tbl l)))
                (push (if (<= column n)
                          (list l column spec)
                        (list l (1+ n) spec t))
                      plan))
              (setq point-line l))))))
    (nreverse plan)))

;;; Evaluation

(defun org-table-loeb--cell-name (tbl width cell)
  "Return the reference of CELL as a string like \"@2$3\".
CELL is the index of a field of TBL, whose lines have WIDTH fields."
  (format "@%d$%d"
          (aref (org-table-loeb--table-dline-numbers tbl) (/ cell width))
          (1+ (% cell width))))

(defun org-table-loeb--compute (tbl plan &optional graph-only)
  "Compute the fields of TBL listed in PLAN.
PLAN is the value of `org-table-loeb--plan'.  Each of its entries is
a node of the computation: one formula applied to one field.  Nodes
are numbered in the order of PLAN, which is the order in which the
classic engine applies them.

Return a plist with the following properties:

:results  List of (LINE COLUMN VALUE) for the fields computed, in the
          order of PLAN, up to the first node whose formula signaled
          an error.
:error    The data of that error, as in `condition-case', or nil.
:failed-field  List (LINE COLUMN) of the field whose formula signaled
          that error, if any.
:cycles   List of circular references, each a list of field
          references as strings.
:forward  Non-nil when some formula reads a field which the classic
          engine computes after it.

When GRAPH-ONLY is non-nil, only analyze the dependencies: the
result has no :results and no :error."
  (let* ((lines (org-table-loeb--table-lines tbl))
         (nlines (length lines))
         (entries (cl-remove 'error plan :key #'car))
         (stop (cdr (assq 'error plan)))
         (count (length entries))
         (width (max 1
                     (cl-loop for row across lines
                              maximize (if (vectorp row) (length row) 0))
                     (cl-loop for entry in entries
                              maximize (nth 1 entry) into column
                              finally return (or column 0))))
         (size (* nlines width))
         ;; Per node: its field, formula, the previous node for the
         ;; same field, whether its field does not exist, the nodes
         ;; it reads, its substituted formula when that is already
         ;; final, the id of its cycle, whether it reads its own
         ;; field, its state, the error it signaled, its value, and
         ;; whether its dependencies have been visited.
         (node-cell (make-vector count 0))
         (node-spec (make-vector count nil))
         (node-prev (make-vector count nil))
         (node-phantom (make-bool-vector count nil))
         (node-deps (make-vector count nil))
         (node-cache (make-vector count nil))
         (node-scc (make-vector count nil))
         (node-self (make-bool-vector count nil))
         (node-state (make-vector count nil))
         (node-error (make-vector count nil))
         (node-raw (make-vector count nil))
         (visited (make-bool-vector count nil))
         ;; Per field: its last node, a mark for the analysis, and
         ;; the node at which the field comes into existence: 0 for
         ;; the fields of the table, the node of the formula creating
         ;; its column for others.
         (last (make-vector size nil))
         (seen (make-vector size nil))
         (born (make-vector size 0))
         (lengths (copy-sequence
                   (or (org-table-loeb--table-lengths tbl)
                       (cl-map 'vector
                               (lambda (row)
                                 (if (vectorp row) (length row) 0))
                               lines))))
         (resolve-forward org-table-loeb-resolve-forward-references)
         ;; The number of fields of line L when node X is computed.
         (length-at
          (lambda (l x)
            (let ((n (if (vectorp (aref lines l)) (length (aref lines l)) 0)))
              (while (and (> n 0)
                          (> (aref born (+ (* l width) (1- n))) x))
                (cl-decf n))
              n)))
         ;; The node whose value node X gets when reading field CELL,
         ;; or nil when it gets the text of the table.
         (resolve
          (lambda (cell x)
            (if (= cell (aref node-cell x))
                ;; A formula reads its own field as it is before the
                ;; formula is applied.
                (aref node-prev x)
              (let ((node (aref last cell)))
                (while (and node
                            (or (aref node-phantom node)
                                (eq (aref node-state node) 'running)
                                ;; A node which the classic engine
                                ;; computes later.
                                (and (> node x)
                                     (or (not resolve-forward)
                                         (and (aref node-scc node)
                                              (eq (aref node-scc node)
                                                  (aref node-scc x)))))))
                  (setq node (aref node-prev node)))
                node))))
         (index 0)
         components cycles forward)
    ;; Register the nodes.
    (dotimes (l nlines)
      (cl-loop for c from (aref lengths l) below width
               do (aset born (+ (* l width) c) most-positive-fixnum)))
    (pcase-dolist (`(,line ,column ,spec ,phantom) entries)
      (let ((cell (+ (* line width) (1- column))))
        (aset node-cell index cell)
        (aset node-spec index spec)
        (aset node-prev index (aref last cell))
        (aset last cell index)
        (if phantom
            (aset node-phantom index t)
          (cl-loop for c from (aref lengths line) below column
                   do (aset born (+ (* line width) c) index))
          (aset lengths line (max (aref lengths line) column))))
      (cl-incf index))
    ;; Find what each node reads by substituting its references
    ;; against the current text of the table.
    (dotimes (x count)
      (let* ((cell (aref node-cell x))
             (line (/ cell width))
             (column (1+ (% cell width)))
             (found nil)
             (len (lambda (l) (funcall length-at l x)))
             (get (lambda (l c)
                    (let ((value (and (<= c (funcall len l))
                                      (org-table-loeb--old tbl l c))))
                      (when value
                        (let ((other (+ (* l width) (1- c))))
                          (when (and (aref last other)
                                     (not (eq (aref seen other) x)))
                            (aset seen other x)
                            (push other found))))
                      value)))
             (substituted
              (condition-case nil
                  (org-table-loeb--substitute
                   (aref node-spec x) tbl line column get len)
                (error nil)))
             (deps nil))
        (dolist (other found)
          (when (= other cell) (aset node-self x t))
          (let ((node (funcall resolve other x)))
            (when node
              (push node deps)
              (when (> node x) (setq forward t)))))
        (aset node-deps x deps)
        ;; A formula which reads no other node does not need to be
        ;; substituted again.
        (when (and substituted (null deps))
          (aset node-cache x substituted))))
    ;; Find the circular references.
    (setq components
          (org-table-loeb--tarjan-scc (lambda (x) (aref node-deps x))
                                      (number-sequence 0 (1- count))))
    (let ((id 0))
      (dolist (component components)
        (cond
         ((cdr component)
          (cl-incf id)
          (dolist (x component) (aset node-scc x id))
          (push (sort (copy-sequence component) #'<) cycles))
         ((aref node-self (car component))
          (push component cycles)))))
    (setq cycles
          (mapcar (lambda (cycle)
                    (delete-dups
                     (mapcar (lambda (x)
                               (org-table-loeb--cell-name
                                tbl width (aref node-cell x)))
                             cycle)))
                  (sort cycles (lambda (a b) (< (car a) (car b))))))
    (if graph-only
        (list :cycles cycles :forward forward)
      (when (and cycles (not org-table-loeb-allow-cycles))
        (user-error "Circular dependency detected in table formulas: %s"
                    (let ((cycle (car cycles)))
                      (mapconcat #'identity
                                 (append cycle (list (car cycle)))
                                 " -> "))))
      ;; Build the closures and tie the knot.
      (let* ((fs (make-vector count nil))
             failure failed thunks)
        (dotimes (x count)
          (aset
           fs x
           (lambda (thunks)
             (let* ((cell (aref node-cell x))
                    (line (/ cell width))
                    (column (1+ (% cell width)))
                    (spec (aref node-spec x))
                    (len (lambda (l) (funcall length-at l x)))
                    (get
                     (lambda (l c)
                       (when (and (>= c 1) (<= c (funcall len l)))
                         (let ((node (funcall resolve
                                              (+ (* l width) (1- c)) x)))
                           (cond
                            ((null node) (aref (aref lines l) (1- c)))
                            ;; The formula of that field failed: so
                            ;; does this one.
                            ((aref node-error node)
                             (signal (car (aref node-error node))
                                     (cdr (aref node-error node))))
                            (t (thunk-force (aref thunks node)))))))))
               (aset node-state x 'running)
               (condition-case err
                   (let* ((form (or (aref node-cache x)
                                    (org-table-loeb--substitute
                                     spec tbl line column get len)))
                          (value (org-table-loeb--evaluate
                                  spec (car form) (cdr form)
                                  tbl line column x)))
                     (aset node-raw x value)
                     (aset node-state x 'done)
                     (org-table-loeb--normalize value))
                 (error
                  (aset node-state x nil)
                  (aset node-error x err)
                  (signal (car err) (cdr err))))))))
        (setq thunks
              (org-table-loeb--loeb
               fs (lambda (fn closures) (cl-map 'vector fn closures))))
        ;; Force the thunks in the order of the classic engine, and
        ;; stop at the first error like it does.  Before a node, force
        ;; the nodes it reads, walking the dependencies with an
        ;; explicit stack so that a long chain of forward references
        ;; does not exhaust `max-lisp-eval-depth'.
        (catch 'failed
          (dotimes (x count)
            (when (and forward (aref node-deps x))
              (let ((stack (list (cons x (aref node-deps x)))))
                (while stack
                  (let* ((frame (car stack))
                         (v (car frame))
                         (next nil))
                    (while (and (not next) (cdr frame))
                      (let ((d (cadr frame)))
                        (setcdr frame (cddr frame))
                        (unless (or (aref visited d)
                                    (aref node-state d)
                                    (aref node-error d)
                                    ;; Read as it was, see `resolve'.
                                    (and (> d v)
                                         (aref node-scc d)
                                         (eq (aref node-scc d)
                                             (aref node-scc v))))
                          (setq next d))))
                    (if next
                        (progn (aset visited next t)
                               (push (cons next (aref node-deps next)) stack))
                      (pop stack)
                      (unless (= v x)
                        (condition-case nil
                            (thunk-force (aref thunks v))
                          (error nil))))))))
            (condition-case err
                (thunk-force (aref thunks x))
              (error (setq failure err failed x)
                     (throw 'failed nil)))))
        (list :results
              (cl-loop for x from 0 below (or failed count)
                       unless (aref node-phantom x)
                       collect (let ((cell (aref node-cell x)))
                                 (list (/ cell width) (1+ (% cell width))
                                       (aref node-raw x))))
              :error (or failure stop)
              :failed-field
              (and failed (not (aref node-phantom failed))
                   (let ((cell (aref node-cell failed)))
                     (list (/ cell width) (1+ (% cell width)))))
              :cycles cycles
              :forward forward)))))

;;; Recalculating a table given as a list

(defmacro org-table-loeb--with-lisp-table (table &rest body)
  "Execute BODY with TABLE analyzed as by `org-table-analyze'.
TABLE is a list as returned by `org-table-to-lisp'."
  (declare (indent 1) (debug (form body)))
  (org-with-gensyms (analysis)
                    `(let* ((,analysis (org-table-loeb--analyze-lisp ,table))
                            (org-table-dlines (nth 0 ,analysis))
                            (org-table-current-line-types (nth 1 ,analysis))
                            (org-table-hlines (nth 2 ,analysis))
                            (org-table-current-ncol (nth 3 ,analysis))
                            (org-table-column-names (nth 4 ,analysis))
                            (org-table-column-name-regexp (nth 5 ,analysis))
                            (org-table-local-parameters (nth 6 ,analysis))
                            (org-table-named-field-locations (nth 7 ,analysis)))
                       ,@body)))

;;;###autoload
(defun org-table-loeb-recalculate (table formulas-alist &optional _env)
  "Recalculate TABLE using loeb-based evaluation.
TABLE is a list as returned by `org-table-to-lisp'.  FORMULAS-ALIST
is an alist of (TARGET . FORMULA) as returned by
`org-table-get-stored-formulas'; see `org-table-loeb--parse-formulas'.

Return a new table with all formulas evaluated.  Signal the error
which recalculating the table in a buffer would signal.

The optional third argument is ignored and is accepted for
compatibility."
  (if (not (cl-some #'consp table))
      (copy-sequence table)
    (org-table-loeb--with-lisp-table table
                                     (let* ((tbl (org-table-loeb--table-from-lisp table))
                                            (state (org-table-loeb--compute
                                                    tbl (org-table-loeb--plan tbl formulas-alist 0)))
                                            (failure (plist-get state :error))
                                            (lines (org-table-loeb--table-lines tbl)))
                                       (when failure
                                         (signal (car failure) (cdr failure)))
                                       (pcase-dolist (`(,line ,column ,value) (plist-get state :results))
                                         (aset (aref lines line) (1- column)
                                               (org-table-loeb--normalize value)))
                                       (org-table-loeb--table-to-lisp tbl)))))

;;; Recalculating the table at point

(defun org-table-loeb--display-debug-log ()
  "Display collected debug entries in `*Substitution History*' buffer.
Each entry is shown one at a time, prompting the user to continue."
  (when (and org-table-formula-debug org-table-loeb--debug-log)
    (dolist (entry (sort (copy-sequence org-table-loeb--debug-log)
                         (lambda (a b)
                           (< (plist-get a :order) (plist-get b :order)))))
      (let ((wcf (current-window-configuration))
            (result (plist-get entry :result))
            bw)
        (with-output-to-temp-buffer "*Substitution History*"
          (princ (format "Substitution history of formula
Cell:   %s
Orig:   %s
$xyz->  %s
@r$c->  %s
$1->    %s\n"
                         (plist-get entry :cell)
                         (plist-get entry :orig)
                         (plist-get entry :names)
                         (plist-get entry :refs)
                         (plist-get entry :subst)))
          (if (consp result)
              (princ (format "        %s^\nError:  %s"
                             (make-string (car result) ?\-) (nth 1 result)))
            (princ (format "Result: %s\nFormat: %s\nFinal:  %s"
                           result
                           (plist-get entry :format)
                           (plist-get entry :final)))))
        (setq bw (get-buffer-window "*Substitution History*"))
        (org-fit-window-to-buffer bw)
        (unless (let (inhibit-redisplay)
                  (y-or-n-p "Debugging Formula.  Continue to next? "))
          (org-table-align)
          (user-error "Abort"))
        (delete-window bw)
        (message "")
        (set-window-configuration wcf)))))

(defun org-table-loeb--table-at-point (begin)
  "Return the table structure for the table at point.
BEGIN is the beginning of the table."
  (let ((tbl (org-table-loeb--table-from-lisp (org-table-to-lisp)))
        (buffer (current-buffer)))
    (setf (org-table-loeb--table-goto tbl)
          (lambda (line column)
            (set-buffer buffer)
            (goto-char begin)
            (forward-line line)
            (org-table-goto-column column)))
    tbl))

(defun org-table-loeb--store (results begin)
  "Store RESULTS in the table which begins at BEGIN.
RESULTS is a list of (LINE COLUMN VALUE)."
  (let ((current 0))
    (goto-char begin)
    (pcase-dolist (`(,line ,column ,value) results)
      (forward-line (- line current))
      (setq current line)
      (org-table-goto-column column nil 'force)
      (org-table-justify-field-maybe value))))

(defun org-table-loeb--structural-results-p (results)
  "Non-nil when storing RESULTS would change the structure of the table.
RESULTS is a list of (LINE COLUMN VALUE).  A value containing
a vertical bar splits its field in two when it is stored, so that
the fields of the table no longer are those which the formulas were
computed for.  Such a table is left to the classic engine."
  (cl-some (lambda (result)
             (let ((value (nth 2 result)))
               (and (stringp value) (string-match-p "|" value))))
           results))

(defun org-table-loeb--recalculate-table (noalign)
  "Recalculate the table at point with the loeb engine.
The table must have been analyzed with `org-table-analyze'.  If
NOALIGN is non-nil, do not re-align the table afterwards.

This is the part of `org-table-recalculate' which applies all
formulas to all lines, and has the same effects and return value."
  (let ((eqlist (org-table-get-stored-formulas))
        (inhibit-redisplay (not debug-on-error))
        (log-first-time (current-time))
        (table-beg (copy-marker org-table-current-begin-pos))
        (table-end (org-table-end))
        (org-table-loeb--debug-log nil))
    (unwind-protect
        (when eqlist
          (let (failure count fallback)
            (org-fold-core-ignore-modifications
             (org-table-with-shrunk-columns
              (org-table-save-field
               (let* ((line (count-lines table-beg (line-beginning-position)))
                      (tbl (org-table-loeb--table-at-point table-beg))
                      (state (org-table-loeb--compute
                              tbl (org-table-loeb--plan tbl eqlist line)))
                      (results (plist-get state :results)))
                 (setq failure (plist-get state :error))
                 (setq count (org-table-loeb--table-line-count tbl))
                 (if (org-table-loeb--structural-results-p results)
                     (setq fallback t)
                   (org-combine-change-calls table-beg table-end
                                             (org-table-loeb--store results table-beg)
                                             ;; The classic engine creates the field of
                                             ;; a formula before evaluating it.
                                             (pcase (plist-get state :failed-field)
                                               (`(,l ,c)
                                                (goto-char table-beg)
                                                (forward-line l)
                                                (org-table-goto-column c nil 'force)))))))))
            (cond
             (fallback
              ;; Nothing has been stored yet.
              (let ((org-table-formula-engine 'classic))
                (org-table-recalculate 'all noalign)))
             (t
              (when failure
                (signal (car failure) (cdr failure)))
              (org-table-loeb--display-debug-log)
              (unless noalign
                (when org-table-may-need-update (org-table-align))
                (org-table-message-once-per-second
                 log-first-time "Re-applying formulas to %d lines... done"
                 count))
              (org-table-message-once-per-second
               log-first-time "Re-applying formulas... done")))))
      (set-marker table-beg nil))))

;;;###autoload
(defun org-table-recalculate-loeb (&optional noalign)
  "Recalculate the current table using loeb-based evaluation.
This applies all stored formulas to all lines of the table, like
`org-table-recalculate' with a prefix argument, whatever the value
of `org-table-formula-engine'.

If NOALIGN is non-nil, do not re-align the table after recalculation."
  (interactive nil org-mode)
  ;; If on a TBLFM line, move up to the table first.
  (forward-line 0)
  (while (looking-at "[ \t]*#\\+TBLFM:")
    (forward-line -1))
  (unless (org-at-table-p)
    (user-error "Not at a table"))
  (org-table-analyze)
  (org-table-loeb--recalculate-table noalign))

(defun org-table-loeb-cycles ()
  "Return the circular references in the formulas of the table at point.
The value is a list of cycles.  Each cycle is a list of references
like \"@2$3\" to the fields which depend on each other, or a single
reference to a field whose formula reads the field itself."
  (unless (org-at-table-p)
    (user-error "Not at a table"))
  (org-table-analyze)
  (let ((eqlist (org-table-get-stored-formulas))
        (begin (marker-position org-table-current-begin-pos)))
    (when eqlist
      (let* ((line (count-lines begin (line-beginning-position)))
             (tbl (org-table-loeb--table-at-point begin))
             (org-table-formula-create-columns
              (and org-table-formula-create-columns t)))
        (plist-get (org-table-loeb--compute
                    tbl (org-table-loeb--plan tbl eqlist line) t)
                   :cycles)))))

;;;###autoload
(defun org-table-loeb-show-cycles ()
  "Display the circular references in the formulas of the table at point."
  (interactive nil org-mode)
  (let ((cycles (org-table-loeb-cycles)))
    (if (not cycles)
        (message "No circular reference in the formulas of this table")
      (message "Circular references: %s"
               (mapconcat (lambda (cycle)
                            (mapconcat #'identity
                                       (append cycle (list (car cycle)))
                                       " -> "))
                          cycles
                          "; ")))))

;;; Integration via Advice

(defun org-table-loeb--recalculate-advice (orig-fn &optional all noalign)
  "Dispatch to loeb engine when `org-table-formula-engine' is `loeb'.
ORIG-FN is the original `org-table-recalculate' function.
ALL and NOALIGN are passed through as in `org-table-recalculate'.

The loeb engine recalculates the table when ALL is non-nil.  When
ALL asks for iteration, ORIG-FN calls `org-table-iterate', which
recalculates the whole table repeatedly and so comes back here."
  (if (and (eq org-table-formula-engine 'loeb)
           all
           (not (or (eq all 'iterate) (equal all '(16)))))
      (progn
        (unless (memq this-command org-recalc-commands)
          (push this-command org-recalc-commands))
        (unless (org-at-table-p) (user-error "Not at a table"))
        (org-table-analyze)
        (org-table-loeb--recalculate-table noalign))
    (funcall orig-fn all noalign)))

;;;###autoload
(defun org-table-loeb-mode (&optional arg)
  "Toggle the use of the loeb engine for Org table recalculation.
With a prefix ARG, enable loeb engine if ARG is positive, disable otherwise.

When enabled, `org-table-recalculate' with a prefix argument (recalculate
all) will use the loeb-based lazy evaluation engine instead of the classic
engine."
  (interactive "P")
  (setq org-table-formula-engine
        (if (if arg
                (> (prefix-numeric-value arg) 0)
              (eq org-table-formula-engine 'classic))
            'loeb
          'classic))
  (message "Org table formula engine: %s"
           (if (eq org-table-formula-engine 'loeb)
               "loeb (lazy evaluation)"
             "classic")))

;;;###autoload
(defun org-table-loeb-install ()
  "Install the loeb engine as an engine for `org-table-recalculate'.
This adds an advice to `org-table-recalculate' which recalculates
whole tables with the loeb engine when `org-table-formula-engine' is
`loeb'."
  (advice-add 'org-table-recalculate
              :around #'org-table-loeb--recalculate-advice))

(defun org-table-loeb-uninstall ()
  "Remove the advice installed by `org-table-loeb-install'."
  (advice-remove 'org-table-recalculate
                 #'org-table-loeb--recalculate-advice))

(provide 'org-table-loeb)
;;; org-table-loeb.el ends here
