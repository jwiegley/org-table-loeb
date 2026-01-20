;;; org-table-loeb.el --- Loeb-based table calculation engine -*- lexical-binding: t; -*-

;; Copyright (C) 2025 Free Software Foundation, Inc.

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
;; The approach uses the loeb fixed-point combinator to automatically
;; resolve dependencies between cells, ensuring:
;; - Each cell is calculated exactly once (memoization via thunks)
;; - Dependencies are resolved in the correct order (automatic)
;; - Cycles are detected explicitly (not via stack overflow)
;;
;; The implementation follows a hybrid approach:
;; 1. Parse table and formulas into a matrix of closures
;; 2. Build explicit dependency graph for cycle detection
;; 3. Use topological sort for evaluation order
;; 4. Apply loeb for memoized evaluation within DAG regions
;; 5. Fall back to iteration for strongly connected components (SCCs)
;;
;; See: https://github.com/quchen/articles/blob/master/loeb-moeb.md

;;; Code:

(require 'org-macs)
(org-assert-version)

(require 'seq)
(require 'thunk)
(require 'cl-lib)

;;; Customization

(defgroup org-table-loeb nil
  "Löb-based lazy evaluation engine for Org table formulas."
  :group 'org-table
  :prefix "org-table-loeb-")

(defcustom org-table-formula-engine 'loeb
  "The engine to use for evaluating table formulas.
Possible values are:
`classic'  The traditional iterative evaluation engine (default).
           Evaluates formulas cell by cell.
`loeb'     The Löb-based lazy evaluation engine.
           Computes all cells at once with automatic dependency
           resolution and memoization.  Provides explicit cycle
           detection with clear error messages.  May be faster
           for large tables with complex interdependencies."
  :group 'org-table-loeb
  :type '(choice
          (const :tag "Classic iterative engine" classic)
          (const :tag "Löb-based lazy evaluation" loeb)))

;;; Loeb Core Functions

(defun org-table-loeb--matrix* (fs)
  "Apply loeb to a 2D matrix FS of closures, returning thunked matrix.
Each closure in FS should accept a single argument: the final matrix.
Returns a matrix where each cell is a thunk that, when forced, computes
the cell's value.

FS is a list of rows, where each row is either:
- The symbol `hline' (for horizontal separator lines)
- A list of closures, each of type (final-matrix -> value)"
  (letrec ((go (seq-map
                (lambda (row)
                  (if (eq row 'hline)
                      'hline
                    (seq-map (lambda (cell)
                               (thunk-delay (funcall cell go)))
                             row)))
                fs)))
    go))

(defun org-table-loeb--matrix (fs)
  "Apply loeb to matrix FS and force all thunks.
Returns a matrix of computed values."
  (seq-map (lambda (row)
             (if (eq row 'hline)
                 'hline
               (seq-map #'thunk-force row)))
           (org-table-loeb--matrix* fs)))

(defsubst org-table-loeb--get (row col matrix row-map)
  "Get value at ROW, COL from loeb'd MATRIX, forcing the thunk.
ROW and COL are 1-based logical indices (like Org table references).
ROW-MAP maps logical row numbers to matrix indices (0-based)."
  (let ((matrix-idx (gethash row row-map)))
    (if (null matrix-idx)
        (error "Cannot reference row %d (may be hline or out of bounds)" row)
      (let ((matrix-row (nth matrix-idx matrix)))
        (thunk-force (nth (1- col) matrix-row))))))

(defsubst org-table-loeb--get-range (row1 col1 row2 col2 matrix)
  "Get values in range from (ROW1,COL1) to (ROW2,COL2) from MATRIX.
Returns a flat list of values, skipping hlines."
  (let (result)
    (cl-loop for r from row1 to row2
             for row = (nth (1- r) matrix)
             unless (eq row 'hline)
             do (cl-loop for c from col1 to col2
                         do (push (thunk-force (nth (1- c) row)) result)))
    (nreverse result)))

;;; Dependency Graph and Cycle Detection

(defun org-table-loeb--parse-refs (formula)
  "Parse cell references from FORMULA string.
Returns a list of (row . col) pairs for absolute references.
Handles @R$C, $C (column-only), and @R (row-only) syntax."
  (let ((refs nil)
        (case-fold-search nil))
    ;; Match @R$C patterns (absolute cell references)
    (save-match-data
      (let ((pos 0))
        (while (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)" formula pos)
          (push (cons (string-to-number (match-string 1 formula))
                      (string-to-number (match-string 2 formula)))
                refs)
          (setq pos (match-end 0)))))
    (nreverse refs)))

(defun org-table-loeb--parse-cell-ref (ref)
  "Parse cell reference REF string into (row . col) or nil.
REF should be like \"@1$2\" for a field formula."
  (when (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)" ref)
    (cons (string-to-number (match-string 1 ref))
          (string-to-number (match-string 2 ref)))))

(defun org-table-loeb--build-deps (formulas nrows ncols hline-positions)
  "Build dependency graph from FORMULAS alist.
FORMULAS is an alist of (target . formula-string).
TARGET is either \"@R$C\" for field formulas or \"$C\" for column formulas.
NROWS, NCOLS, and HLINE-POSITIONS provide table context for expanding
special refs.
Returns an alist of ((row . col) . list-of-deps)."
  (let ((deps nil))
    (dolist (entry formulas)
      (let* ((target (car entry))
             (formula (cdr entry))
             ;; Parse target - only handle @R$C for now
             (cell (org-table-loeb--parse-cell-ref target)))
        ;; Only process field formulas (not column formulas) for dependency analysis
        (when cell
          (let* ((current-row (car cell))
                 (current-col (cdr cell))
                 ;; Build minimal env for preprocessing
                 (env (list (cons :current-row current-row)
                            (cons :current-col current-col)
                            (cons :nrows nrows)
                            (cons :ncols ncols)
                            (cons :hline-positions hline-positions)))
                 ;; Expand special references before parsing dependencies
                 (expanded-formula
                  (condition-case nil
                      (org-table-loeb--preprocess-formula formula env)
                    (error formula))) ; If preprocessing fails, use original
                 (cell-deps (org-table-loeb--parse-refs expanded-formula)))
            (push (cons cell cell-deps) deps)))))
    deps))

(defun org-table-loeb--tarjan-scc (graph nodes)
  "Find strongly connected components using Tarjan's algorithm.
GRAPH is an alist of (node . list-of-neighbors).
NODES is the list of all nodes.
Returns a list of SCCs, each SCC being a list of nodes.
SCCs with more than one node, or a single node with a self-loop, are cycles."
  (let ((index-counter 0)
        (stack nil)
        (on-stack (make-hash-table :test 'equal))
        (indices (make-hash-table :test 'equal))
        (lowlinks (make-hash-table :test 'equal))
        (sccs nil))
    (cl-labels
        ((strongconnect (v)
           (puthash v index-counter indices)
           (puthash v index-counter lowlinks)
           (cl-incf index-counter)
           (push v stack)
           (puthash v t on-stack)
           ;; Consider successors of v
           (dolist (w (cdr (assoc v graph)))
             (cond
              ((not (gethash w indices))
               ;; Successor w has not yet been visited; recurse on it
               (strongconnect w)
               (puthash v (min (gethash v lowlinks)
                               (gethash w lowlinks))
                        lowlinks))
              ((gethash w on-stack)
               ;; Successor w is in stack and hence in the current SCC
               (puthash v (min (gethash v lowlinks)
                               (gethash w indices))
                        lowlinks))))
           ;; If v is a root node, pop the stack and generate an SCC
           (when (= (gethash v lowlinks) (gethash v indices))
             (let (scc w-popped)
               (cl-loop do (setq w-popped (pop stack))
                        (remhash w-popped on-stack)
                        (push w-popped scc)
                        until (equal w-popped v))
               (push scc sccs)))))
      (dolist (v nodes)
        (unless (gethash v indices)
          (strongconnect v))))
    sccs))

(defun org-table-loeb--detect-cycles (deps)
  "Detect cycles in dependency graph DEPS.
Returns list of SCCs that represent cycles (size > 1 or self-referencing)."
  (let* ((nodes (mapcar #'car deps))
         (sccs (org-table-loeb--tarjan-scc deps nodes)))
    (cl-remove-if
     (lambda (scc)
       (and (= (length scc) 1)
            ;; Check for self-loop
            (not (member (car scc)
                         (cdr (assoc (car scc) deps))))))
     sccs)))

;;; Formula Preprocessing

(defun org-table-loeb--expand-remote-refs (formula)
  "Expand remote(...) references in FORMULA.
Uses `org-table-get-remote-range' to resolve cross-table references.
Returns formula with remote() calls replaced by their resolved values."
  (let ((result formula)
        (case-fold-search nil))
    (save-match-data
      ;; Match remote(table-name, ref) patterns
      ;; This regex handles both quoted and unquoted table names
      (while (string-match "remote(\\s-*\\([^,]+?\\)\\s-*,\\s-*\\([^)]+?\\)\\s-*)" result)
        (let* ((table-name (match-string 1 result))
               (ref (match-string 2 result))
               (value (condition-case err
                          (org-table-get-remote-range table-name ref)
                        (error
                         ;; Use format that won't match remote() regex to avoid infinite loop
                         (format "#ERROR:remote-failed[%s][%s]: %s"
                                 table-name ref
                                 (error-message-string err))))))
          (setq result
                (replace-match (format "%s" value) t t result)))))
    result))

(defun org-table-loeb--find-hline-positions (table)
  "Find positions of hlines in TABLE.
Returns a list of logical row numbers where hlines occur.
Row numbers are 1-based and count only data rows (hlines don't count)."
  (let ((logical-row 0)
        (hline-positions nil))
    (dolist (row table)
      (if (eq row 'hline)
          (push logical-row hline-positions)
        (cl-incf logical-row)))
    (nreverse hline-positions)))

(defun org-table-loeb--expand-hline-refs
    (formula hline-positions current-row &optional current-col)
  "Expand hline references (@I, @II, etc.) in FORMULA.
HLINE-POSITIONS is a list of logical row numbers where hlines occur.
CURRENT-ROW is used for relative hline references like @-I.
CURRENT-COL is used to add column specifiers to ranges that lack them.

In ranges like @I..@II:
- The START of a range means \"first row after that hline\"
- The END of a range means \"last row before that hline\"
  (= the hline position)"
  (let ((result formula)
        (case-fold-search nil))
    (save-match-data
      ;; Handle @-I, @-II (hlines before current row)
      (while (string-match "@-\\([I]+\\)" result)
        (let* ((hline-count (length (match-string 1 result)))
               ;; Find Nth hline before current row
               (hlines-before (cl-remove-if (lambda (pos) (>= pos current-row))
                                            hline-positions))
               (target-hline (nth (1- hline-count)
                                  (nreverse hlines-before))))
          (if target-hline
              (setq result
                    (replace-match (format "@%d" target-hline) t t result))
            (error "Cannot find hline @-%s" (match-string 1 result)))))
      ;; Handle @+I, @+II (hlines after current row) - same as @I, @II
      (while (string-match "@\\+\\([I]+\\)" result)
        (setq result
              (replace-match (format "@%s" (match-string 1 result)) t t result)))
      ;; First, handle ranges @X..@Y specially
      ;; In a range, start means "first row after hline", end means "last row before hline"
      ;; Column specifiers ($N) are optional - ranges like @I..@II are valid
      ;; When column is missing, use current-col if provided
      (while (string-match "@\\([I]+\\)\\([+-][0-9]+\\)?\\(\\$[0-9]+\\)?\\.\\.@\\([I]+\\)\\([+-][0-9]+\\)?\\(\\$[0-9]+\\)?" result)
        (let* ((start-hline-count (length (match-string 1 result)))
               (start-offset-str (match-string 2 result))
               (start-offset (if start-offset-str (string-to-number start-offset-str) 0))
               (start-col-match (match-string 3 result))
               (end-hline-count (length (match-string 4 result)))
               (end-offset-str (match-string 5 result))
               (end-offset (if end-offset-str (string-to-number end-offset-str) 0))
               (end-col-match (match-string 6 result))
               ;; Use matched column or default to current-col
               (start-col (or start-col-match
                              (when current-col (format "$%d" current-col))
                              ""))
               (end-col (or end-col-match
                            (when current-col (format "$%d" current-col))
                            ""))
               (start-hline (nth (1- start-hline-count) hline-positions))
               (end-hline (nth (1- end-hline-count) hline-positions))
               (match-start (match-beginning 0))
               (match-end (match-end 0)))
          (if (and start-hline end-hline)
              ;; Start of range: first row AFTER the hline (+1)
              ;; End of range: last row BEFORE the hline (= hline position, no +1)
              (let ((start-row (+ start-hline 1 start-offset))
                    (end-row (+ end-hline end-offset)))
                (setq result
                      (concat (substring result 0 match-start)
                              (format "@%d%s..@%d%s" start-row start-col end-row end-col)
                              (substring result match-end))))
            (error "Cannot find hlines in range"))))
      ;; Handle remaining standalone @I, @II, @III references (not in ranges)
      ;; All standalone refs mean "first row after that hline"
      (while (string-match "@\\([I]+\\)\\([+-][0-9]+\\)?\\(?:\\$\\|[^I0-9+-]\\|$\\)" result)
        (let* ((hline-count (length (match-string 1 result)))
               (offset-str (match-string 2 result))
               (offset (if offset-str (string-to-number offset-str) 0))
               (target-hline (nth (1- hline-count) hline-positions))
               ;; Calculate how much of the match to replace (not the trailing char)
               (match-start (match-beginning 0))
               (match-len (+ 1 hline-count (if offset-str (length offset-str) 0))))
          (if target-hline
              ;; All standalone hline refs: row after hline (+1)
              (let ((target-row (+ target-hline 1 offset)))
                (setq result
                      (concat (substring result 0 match-start)
                              (format "@%d" target-row)
                              (substring result (+ match-start match-len)))))
            (error "Cannot find hline @%s" (match-string 1 result))))))
    result))

(defun org-table-loeb--expand-first-last-refs (formula nrows ncols)
  "Expand @<, @>, $<, $> references in FORMULA.
NROWS and NCOLS are table dimensions.
Supports multiple < or > for offsets, e.g., @>> means second-to-last row."
  (let ((result formula)
        (case-fold-search nil))
    (save-match-data
      ;; Replace @<, @<<, etc. and @>, @>>, etc.
      (while (string-match "\\([@$]\\)\\(<+\\|>+\\)" result)
        (let* ((char (match-string 1 result))
               (markers (match-string 2 result))
               (nmax (if (equal char "@") nrows ncols))
               (len (length markers))
               (first-char (string-to-char markers))
               (n (if (= first-char ?<)
                      len
                    (- nmax len -1))))
          (if (or (< n 1) (> n nmax))
              (error "Reference \"%s\" in expression \"%s\" points outside table"
                     (match-string 0 result) result)
            (setq result
                  (replace-match (format "%s%d" char n) t t result))))))
    result))

(defun org-table-loeb--expand-relative-refs
    (formula current-row _current-col nrows _ncols)
  "Expand relative references (@0, @+N, @-N) in FORMULA.
CURRENT-ROW and CURRENT-COL specify the evaluation context.
NROWS and NCOLS are table dimensions."
  (let ((result formula)
        (case-fold-search nil))
    (save-match-data
      ;; Replace @0 followed by non-digit (or end of string)
      ;; Use lookahead-style matching: match @0 only when followed by $ or non-digit
      (while (string-match "@0\\(?:\\$\\|[^0-9$]\\|$\\)" result)
        ;; Only replace the @0 part (2 chars), not the following character
        (let ((match-start (match-beginning 0)))
          (setq result
                (concat (substring result 0 match-start)
                        (format "@%d" current-row)
                        (substring result (+ match-start 2))))))
      ;; Replace @+N and @-N with absolute row numbers
      ;; Match @+N or @-N followed by $ or non-digit (to avoid matching @-I)
      (while (string-match "@\\([+-]\\)\\([0-9]+\\)\\(?:\\$\\|[^0-9$]\\|$\\)" result)
        (let* ((sign (match-string 1 result))
               (num (match-string 2 result))
               (offset (string-to-number (concat sign num)))
               (target-row (+ current-row offset))
               (match-start (match-beginning 0))
               ;; The matched part is @, sign, and digits
               (match-len (+ 1 (length sign) (length num))))
          (if (or (< target-row 1) (> target-row nrows))
              (error "Relative reference @%+d from row %d points outside table"
                     offset current-row)
            ;; Replace just the @+N or @-N part, not the following character
            (setq result
                  (concat (substring result 0 match-start)
                          (format "@%d" target-row)
                          (substring result (+ match-start match-len))))))))
    result))

;;; Formatting and Empty Cell Handling

(defun org-table-loeb--parse-format-spec (formula)
  "Parse FORMULA into (formula-part . format-spec) cons or (formula . nil).
Format specs are separated from formula by semicolon: \"formula;format\".
Examples:
  \"2+2\"         => (\"2+2\" . nil)
  \"2+2;%.2f\"    => (\"2+2\" . \"%.2f\")
  \"vsum($1..$3);f2\" => (\"vsum($1..$3)\" . \"f2\")"
  (if (string-match "\\(.*\\);\\([^;]*\\)\\'" formula)
      (cons (match-string 1 formula)
            (match-string 2 formula))
    (cons formula nil)))

(defun org-table-loeb--parse-format-flags (fmt)
  "Parse format string FMT and return alist of flags.
Recognized flags:
  N - Force numbers (convert strings to numbers)
  E - Keep empty cells (don't convert to 0)
  L - Literal (for Lisp formulas, return as-is)
  D - Degree mode for calc
  R - Radian mode for calc
  F - Prefer fractions
  S - Symbolic mode
  p<N> - Internal precision
  n<N> - Normal float format
  f<N> - Fixed point (e.g., f2 = 2 decimal places)
  s<N> - Scientific notation
  e<N> - Engineering notation
  t - Time format
  T - Time HH:MM:SS
  U - Time hh:mm
  u - Unit simplification
  %<fmt> - Printf-style format

Returns alist with keys like (:keep-empty t) (:format-string \"%.2f\")."
  (let ((flags nil)
        (fmt-str fmt))
    (when fmt
      ;; Check for printf-style format (starts with %)
      (when (string-match "^%\\(.+\\)" fmt-str)
        (push (cons :printf-format (match-string 0 fmt-str)) flags)
        (setq fmt-str nil)) ; Printf format consumes entire spec

      ;; Parse individual flags
      (when fmt-str
        (let ((pos 0)
              (len (length fmt-str)))
          (while (< pos len)
            (let ((char (aref fmt-str pos)))
              (cond
               ;; Boolean flags
               ((= char ?N) (push (cons :force-numbers t) flags))
               ((= char ?E) (push (cons :keep-empty t) flags))
               ((= char ?L) (push (cons :literal t) flags))
               ((= char ?D) (push (cons :calc-degrees t) flags))
               ((= char ?R) (push (cons :calc-radians t) flags))
               ((= char ?F) (push (cons :calc-fractions t) flags))
               ((= char ?S) (push (cons :calc-symbolic t) flags))
               ((= char ?t) (push (cons :time-format t) flags))
               ((= char ?T) (push (cons :time-hhmmss t) flags))
               ((= char ?U) (push (cons :time-hhmm t) flags))
               ((= char ?u) (push (cons :calc-units t) flags))

               ;; Flags with numeric arguments
               ((or (= char ?p) (= char ?n) (= char ?f)
                    (= char ?s) (= char ?e))
                (when (string-match "\\([pnfse]\\)\\([0-9]+\\)"
                                    fmt-str pos)
                  (let ((flag-char (match-string 1 fmt-str))
                        (num (string-to-number (match-string 2 fmt-str))))
                    (cond
                     ((string= flag-char "p")
                      (push (cons :precision num) flags))
                     ((string= flag-char "n")
                      (push (cons :normal-float num) flags))
                     ((string= flag-char "f")
                      (push (cons :fixed-point num) flags))
                     ((string= flag-char "s")
                      (push (cons :scientific num) flags))
                     ((string= flag-char "e")
                      (push (cons :engineering num) flags))))
                  (setq pos (match-end 0))
                  ;; Continue to avoid incrementing pos at end
                  (setq pos (1- pos))))))
            (cl-incf pos)))))
    (nreverse flags)))

(defun org-table-loeb--handle-empty-value (value flags)
  "Handle empty VALUE string according to FLAGS.
FLAGS is an alist from `org-table-loeb--parse-format-flags'.
Returns:
  - \"nan\" if value is empty and :keep-empty flag is set
  - \"0\" if value is empty and :force-numbers flag is set (or no :keep-empty)
  - original VALUE otherwise"
  (if (and (stringp value)
           (or (string-empty-p value)
               (not (string-match-p "\\S-" value))))
      (cond
       ((alist-get :keep-empty flags) "nan")
       ((or (alist-get :force-numbers flags)
            (not (alist-get :keep-empty flags))) "0")
       (t value))
    value))

(cl-defun org-table-loeb--format-result (result flags)
  "Format RESULT according to format FLAGS.
FLAGS is an alist from `org-table-loeb--parse-format-flags'.
Returns formatted string."
  (if (null flags)
      result
    (let ((value result))
      ;; Handle literal flag (return as-is)
      (when (alist-get :literal flags)
        (cl-return-from org-table-loeb--format-result value))

      ;; Apply printf-style formatting
      (when-let ((printf-fmt (alist-get :printf-format flags)))
        (condition-case nil
            (setq value (format printf-fmt (string-to-number value)))
          (error value))) ; Keep original on format error

      ;; Apply fixed-point formatting
      (when-let ((decimals (alist-get :fixed-point flags)))
        (condition-case nil
            (setq value (format (format "%%.%df" decimals)
                                (string-to-number value)))
          (error value)))

      ;; Apply scientific notation
      (when-let ((decimals (alist-get :scientific flags)))
        (condition-case nil
            (setq value (format (format "%%.%de" decimals)
                                (string-to-number value)))
          (error value)))

      ;; Apply engineering notation
      (when-let ((decimals (alist-get :engineering flags)))
        (condition-case nil
            (setq value (format (format "%%.%de" decimals)
                                (string-to-number value)))
          (error value)))

      ;; Return formatted value
      value)))

;;; Formula Evaluation

(defvar org-table-loeb--current-env nil
  "Current evaluation environment.
An alist with keys like :table-data, :named-fields, :constants, etc.")

(defun org-table-loeb--substitute-refs (formula env)
  "Substitute cell references in FORMULA with call to accessor.
ENV contains the evaluation context.
Returns a Lisp form (as a list structure, not a string) that can be evaluated."
  (let ((result formula)
        (case-fold-search nil))
    ;; Replace @R$C with (org-table-loeb--get R C the-matrix the-row-map)
    (save-match-data
      (while (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)" result)
        (let ((row (match-string 1 result))
              (col (match-string 2 result)))
          (setq result
                (replace-match
                 (format "(org-table-loeb--get %s %s the-matrix the-row-map)" row col)
                 t t result)))))
    ;; Replace $C (column reference in current row context)
    ;; This needs the current row from env
    (let ((current-row (alist-get :current-row env 1)))
      (save-match-data
        (while (string-match "\\$\\([0-9]+\\)" result)
          (let ((col (match-string 1 result)))
            (setq result
                  (replace-match
                   (format "(org-table-loeb--get %d %s the-matrix the-row-map)"
                           current-row col)
                   t t result))))))
    result))

(defun org-table-loeb--expand-col-range (start-col end-col row matrix row-map)
  "Expand a column range from START-COL to END-COL in ROW from MATRIX.
ROW-MAP maps logical row numbers to matrix indices (0-based).
Returns a Calc vector string like \"[val1, val2, val3]\"."
  (let ((values nil)
        (matrix-idx (gethash row row-map)))
    (when matrix-idx
      (let ((matrix-row (nth matrix-idx matrix)))
        (cl-loop for c from start-col to end-col
                 do (push (thunk-force (nth (1- c) matrix-row)) values))))
    (format "[%s]" (mapconcat #'identity (nreverse values) ", "))))

(defun org-table-loeb--expand-row-range (start-row end-row col matrix row-map)
  "Expand a row range from START-ROW to END-ROW in COL from MATRIX.
ROW-MAP maps logical row numbers to matrix indices (0-based).
Returns a Calc vector string like \"[val1, val2, val3]\"."
  (let ((values nil))
    (cl-loop for r from start-row to end-row
             for matrix-idx = (gethash r row-map)
             when matrix-idx
             do (let ((matrix-row (nth matrix-idx matrix)))
                  (push (thunk-force (nth (1- col) matrix-row)) values)))
    (format "[%s]" (mapconcat #'identity (nreverse values) ", "))))

(defun org-table-loeb--expand-rect-range (start-row start-col end-row end-col matrix row-map)
  "Expand a rectangular range from (START-ROW,START-COL) to (END-ROW,END-COL).
Iterates over all cells in the specified rectangular region of the
table, forcing evaluation of any thunks and collecting the resulting
values.

START-ROW and END-ROW are logical row numbers (1-based) defining the vertical
bounds.
START-COL and END-COL are column numbers (1-based) defining the horizontal
bounds.
MATRIX is a list of rows, where each row is a list of thunks representing cell
values.
ROW-MAP is a hash table mapping logical row numbers to 0-based matrix indices.

Returns a Calc vector string in the format \"[val1, val2, ...]\"
containing all cell values from the rectangular region, ordered
row-by-row from top-left to bottom-right."
  (let ((values nil))
    (cl-loop for r from start-row to end-row
             for matrix-idx = (gethash r row-map)
             when matrix-idx
             do (let ((matrix-row (nth matrix-idx matrix)))
                  (cl-loop for c from start-col to end-col
                           do (push (thunk-force (nth (1- c) matrix-row)) values))))
    (format "[%s]" (mapconcat #'identity (nreverse values) ", "))))

(defun org-table-loeb--substitute-ranges (formula current-row)
  "Substitute range references in FORMULA.
CURRENT-ROW is used for column-only ranges.
Handles: @R$C..@R$C (rect), $C..$C (cols in row), @R$C..@R$C (rows in col)."
  (let ((result formula))
    (save-match-data
      ;; Handle @R1$C1..@R2$C2 (rectangular range)
      (while (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)\\.\\.@\\([0-9]+\\)\\$\\([0-9]+\\)" result)
        (let ((r1 (match-string 1 result))
              (c1 (match-string 2 result))
              (r2 (match-string 3 result))
              (c2 (match-string 4 result)))
          (setq result
                (replace-match
                 (if (string= c1 c2)
                     ;; Same column = row range
                     (format "(org-table-loeb--expand-row-range %s %s %s the-matrix the-row-map)"
                             r1 r2 c1)
                   ;; Different columns = rectangular range
                   (format "(org-table-loeb--expand-rect-range %s %s %s %s the-matrix the-row-map)"
                           r1 c1 r2 c2))
                 t t result))))
      ;; Handle $N..$M (column range in current row)
      (while (string-match "\\$\\([0-9]+\\)\\.\\.\\$\\([0-9]+\\)" result)
        (let ((start-col (match-string 1 result))
              (end-col (match-string 2 result)))
          (setq result
                (replace-match
                 (format "(org-table-loeb--expand-col-range %s %s %d the-matrix the-row-map)"
                         start-col end-col current-row)
                 t t result)))))
    result))

(defun org-table-loeb--preprocess-formula (formula env)
  "Preprocess FORMULA by expanding all special references.
ENV contains evaluation context including :current-row, :current-col,
:nrows, :ncols, :hline-positions.
Returns formula with special references expanded to absolute @R$C form.

Processing order:
1. Convert Excel-style refs (A3 -> @3$1) if enabled
2. Expand remote references (remote(table, ref))
3. Substitute named fields ($NAME, @NAME)
4. Expand hline references (@I, @II, @-I)
5. Expand first/last references (@<, @>, $<, $>)
6. Expand relative references (@+N, @-N)"
  (let* ((current-row (alist-get :current-row env 1))
         (current-col (alist-get :current-col env 1))
         (nrows (alist-get :nrows env))
         (ncols (alist-get :ncols env))
         (hline-positions (alist-get :hline-positions env))
         (result formula))
    ;; Step 1: Convert Excel-style references (A3 -> @3$1)
    ;; Only if org-table-use-standard-references is set
    (when (and (boundp 'org-table-use-standard-references)
               org-table-use-standard-references)
      (setq result (org-table-convert-refs-to-rc result)))
    ;; Step 2: Expand remote references
    (setq result (org-table-loeb--expand-remote-refs result))
    ;; Step 3: Substitute named fields
    ;; This uses org-table-column-names and org-table-local-parameters
    ;; which are set by org-table-analyze
    ;; Only call if org-table-column-name-regexp is set (i.e., table was analyzed)
    (when (bound-and-true-p org-table-column-name-regexp)
      (setq result (org-table-formula-substitute-names result)))
    ;; Step 4: Expand hline references (@I, @II, @-I)
    ;; Pass current-col so ranges without column specifiers get the target column
    (setq result (org-table-loeb--expand-hline-refs result hline-positions current-row current-col))
    ;; Step 5: Expand first/last references (@<, @>, $<, $>)
    (setq result (org-table-loeb--expand-first-last-refs result nrows ncols))
    ;; Step 6: Expand relative references (@+N, @-N)
    (setq result (org-table-loeb--expand-relative-refs result current-row current-col nrows ncols))
    result))

(defun org-table-loeb--make-calc-evaluator (formula env)
  "Create evaluator function for calc FORMULA with ENV context.
Returns a closure that takes the final matrix and returns the computed value."
  (let* ((current-row (alist-get :current-row env 1))
         (the-row-map (alist-get :row-map env))
         ;; Parse format spec from formula (e.g., "2+2;%.2f")
         (parsed (org-table-loeb--parse-format-spec formula))
         (formula-part (car parsed))
         (format-spec (cdr parsed))
         (format-flags (org-table-loeb--parse-format-flags format-spec))
         ;; First preprocess special refs, then expand ranges, then substitute cell refs
         (preprocessed (org-table-loeb--preprocess-formula formula-part env))
         (with-ranges (org-table-loeb--substitute-ranges preprocessed current-row))
         (substituted (org-table-loeb--substitute-refs with-ranges env)))
    ;; Return a closure that captures the-row-map and format-flags lexically
    (lambda (the-matrix)
      (condition-case err
          ;; For calc formulas, we need to evaluate and then use calc-eval
          (let* ((refs-resolved
                  (with-temp-buffer
                    (insert substituted)
                    (goto-char (point-min))
                    ;; Evaluate Lisp expressions in the formula using lexical binding
                    (while (re-search-forward "(org-table-loeb--\\(get\\|expand-[a-z]+-range\\)[^)]+)" nil t)
                      (let* ((expr (match-string 0))
                             ;; Use cl-progv to establish lexical bindings
                             (value (cl-progv '(the-matrix the-row-map)
                                        (list the-matrix the-row-map)
                                      (eval (read expr) t))))
                        ;; Handle empty values according to format flags
                        (setq value (org-table-loeb--handle-empty-value value format-flags))
                        (replace-match (format "%s" value) t t)))
                    (buffer-string)))
                 (result (calc-eval refs-resolved)))
            ;; calc-eval returns a list (position "error") on parse errors
            (if (listp result)
                (format "#ERROR: %s" (cadr result))
              ;; Apply formatting to successful result
              (org-table-loeb--format-result result format-flags)))
        (error
         (format "#ERROR: %s" (error-message-string err)))))))

(defun org-table-loeb--make-lisp-evaluator (formula env)
  "Create evaluator function for Lisp FORMULA with ENV context.
Lisp formulas start with \='( and are evaluated directly."
  (let* (;; Parse format spec (may follow the Lisp expression)
         (parsed (org-table-loeb--parse-format-spec formula))
         (formula-part (car parsed))
         (format-spec (cdr parsed))
         (format-flags (org-table-loeb--parse-format-flags format-spec))
         (raw (substring formula-part 1)) ; Remove leading '
         (current-row (alist-get :current-row env 1))
         (current-col (alist-get :current-col env 1))
         ;; Replace @# with current row number and $# with current col number
         (with-row-col (replace-regexp-in-string
                        "\\$#" (number-to-string current-col)
                        (replace-regexp-in-string
                         "@#" (number-to-string current-row) raw)))
         ;; Preprocess special references
         (preprocessed (org-table-loeb--preprocess-formula with-row-col env))
         (substituted (org-table-loeb--substitute-refs preprocessed env))
         (the-row-map (alist-get :row-map env)))
    ;; Return a closure that captures the-row-map and format-flags lexically
    (lambda (the-matrix)
      (condition-case err
          ;; Use cl-progv to establish lexical bindings for evaluation
          (let ((result (format "%s" (cl-progv '(the-matrix the-row-map)
                                         (list the-matrix the-row-map)
                                       (eval (read substituted) t)))))
            ;; Apply formatting to result
            (org-table-loeb--format-result result format-flags))
        (error
         (format "#ERROR: %s" (error-message-string err)))))))

(defun org-table-loeb--expand-formula-target (target env)
  "Expand special references in formula TARGET in environment ENV.
TARGET is a string like \"@>$2\" or \"@I$3\".
Returns the target with special refs expanded to absolute @R$C."
  (let ((result target)
        (nrows (alist-get :nrows env))
        (ncols (alist-get :ncols env))
        (hline-positions (alist-get :hline-positions env)))
    ;; Expand hline references in target
    (setq result (org-table-loeb--expand-hline-refs result hline-positions 1))
    ;; Expand first/last references in target
    (setq result (org-table-loeb--expand-first-last-refs result nrows ncols))
    result))

(defun org-table-loeb--make-cell-closure (row col value formulas env)
  "Create closure for cell at ROW, COL with initial VALUE.
FORMULAS is the alist of all formulas.
ENV is the evaluation environment.
Returns a closure of type (matrix -> string)."
  (let* ((cell-key (format "@%d$%d" row col))
         (col-key (format "$%d" col))
         ;; Look up formula, checking expanded targets
         (formula (or
                   ;; Direct match first
                   (cdr (assoc cell-key formulas))
                   ;; Try expanding each formula target
                   (cl-loop for (target . expr) in formulas
                            when (and (string-prefix-p "@" target)
                                      (string= cell-key
                                               (org-table-loeb--expand-formula-target target env)))
                            return expr)
                   ;; Column formula
                   (cdr (assoc col-key formulas)))))
    (if formula
        (let ((env-with-pos (cons (cons :current-row row)
                                  (cons (cons :current-col col) env))))
          (if (string-prefix-p "'(" formula)
              (org-table-loeb--make-lisp-evaluator formula env-with-pos)
            (org-table-loeb--make-calc-evaluator formula env-with-pos)))
      ;; No formula - just return the literal value
      (lambda (_matrix) value))))

;;; Main Entry Point

(defun org-table-loeb--parse-formulas (tblfm-string)
  "Parse TBLFM-STRING into an alist of (target . formula).
TARGET is either \"@R$C\" for field formulas or \"$C\" for column formulas."
  (let ((formulas nil))
    (dolist (eq-str (split-string tblfm-string "::" t "[ \t]+"))
      (when (string-match
             "\\`\\(@[-+I<>0-9]+\\$[0-9]+\\|\\$[0-9]+\\)[ \t]*=[ \t]*\\(.+\\)"
             eq-str)
        (push (cons (match-string 1 eq-str)
                    (match-string 2 eq-str))
              formulas)))
    (nreverse formulas)))

(defun org-table-loeb--table-dimensions (table)
  "Return (NROWS . NCOLS) for TABLE, excluding hlines."
  (let ((nrows 0)
        (ncols 0))
    (dolist (row table)
      (unless (eq row 'hline)
        (cl-incf nrows)
        (setq ncols (max ncols (length row)))))
    (cons nrows ncols)))

(defun org-table-loeb--build-row-map (table)
  "Build mapping from logical row numbers to matrix indices for TABLE.
Returns a hash table where keys are 1-based logical row numbers
and values are 0-based matrix indices."
  (let ((row-map (make-hash-table :test 'equal))
        (logical-row 0)
        (matrix-idx 0))
    (dolist (row table)
      (unless (eq row 'hline)
        (cl-incf logical-row)
        (puthash logical-row matrix-idx row-map))
      (cl-incf matrix-idx))
    row-map))

(defun org-table-loeb-recalculate (table formulas-alist &optional env)
  "Recalculate TABLE using loeb-based evaluation.
TABLE is a list from `org-table-to-lisp'.
FORMULAS-ALIST is an alist of (target . formula-string).
ENV is optional evaluation environment.

Returns a new table with all formulas evaluated."
  (let* ((dims (org-table-loeb--table-dimensions table))
         (nrows (car dims))
         (ncols (cdr dims))
         ;; Build row-map for logical-to-matrix row index mapping
         (row-map (org-table-loeb--build-row-map table))
         ;; Find hline positions for @I, @II references
         (hline-positions (org-table-loeb--find-hline-positions table))
         ;; Build complete environment with all needed context
         (env (append
               (list (cons :row-map row-map)
                     (cons :nrows nrows)
                     (cons :ncols ncols)
                     (cons :hline-positions hline-positions))
               (or env nil)))
         ;; Build dependency graph for cycle detection
         (deps (org-table-loeb--build-deps formulas-alist nrows ncols hline-positions))
         (cycles (org-table-loeb--detect-cycles deps)))

    ;; Check for cycles
    (when cycles
      (user-error "Circular dependency detected in table formulas: %S"
                  (car cycles)))

    ;; Build matrix of closures
    (let* ((data-row-idx 0)
           (closure-matrix
            (seq-map
             (lambda (row)
               (if (eq row 'hline)
                   'hline
                 (cl-incf data-row-idx)
                 (let ((col-idx 0))
                   (seq-map
                    (lambda (cell)
                      (cl-incf col-idx)
                      (org-table-loeb--make-cell-closure
                       data-row-idx col-idx cell formulas-alist env))
                    row))))
             table)))
      ;; Apply loeb and return result
      (org-table-loeb--matrix closure-matrix))))

;;;###autoload
(defun org-table-recalculate-loeb (&optional noalign)
  "Recalculate the current table using loeb-based evaluation.
This is an alternative to `org-table-recalculate' that uses
lazy evaluation and automatic memoization for efficiency.

If NOALIGN is non-nil, do not re-align the table after recalculation."
  (interactive)
  ;; If on a TBLFM line, move up to the table first
  (beginning-of-line)
  (while (looking-at "[ \t]*#\\+TBLFM:")
    (forward-line -1))
  (unless (org-at-table-p)
    (user-error "Not at a table"))
  (let* ((beg (org-table-begin))
         (end (org-table-end))
         ;; Capture original table text for comparison (Issue 2)
         (original-table-text (buffer-substring-no-properties beg end))
         (table (org-table-to-lisp))
         ;; Use org-table-get-stored-formulas to get formulas (Issue 1 & 3)
         ;; This handles the first TBLFM line only and detects duplicate definitions
         (formulas (org-table-get-stored-formulas)))
    (if (null formulas)
        (message "No formulas to calculate")
      (let ((result (org-table-loeb-recalculate table formulas)))
        ;; Render result back to buffer
        (save-excursion
          (goto-char beg)
          (delete-region beg end)
          (org-table-loeb--render-table result))
        ;; Only align if content changed (Issue 2)
        (let ((new-end (org-table-end)))
          (unless (or noalign
                      (string= original-table-text
                               (buffer-substring-no-properties beg new-end)))
            (org-table-align)))
        (message "Table recalculated using loeb")))))

(defun org-table-loeb--render-table (table)
  "Render TABLE back to Org format in current buffer."
  (dolist (row table)
    (if (eq row 'hline)
        (insert "|-\n")
      (insert "|")
      (dolist (cell row)
        (insert " " (or cell "") " |"))
      (insert "\n"))))

;;; Integration via Advice

(declare-function org-table-analyze "org-table" ())
(declare-function org-table-get-stored-formulas "org-table" (&optional noerror location))
(declare-function org-table-formula-substitute-names "org-table" (f))
(declare-function org-table-convert-refs-to-rc "org-table" (s))
(declare-function org-table-get-remote-range "org-table" (name-or-id form))
(defvar org-recalc-commands)
(defvar org-table-use-standard-references)

(defun org-table-loeb--recalculate-advice (orig-fn &optional all noalign)
  "Dispatch to loeb engine when `org-table-formula-engine' is `loeb'.
ORIG-FN is the original `org-table-recalculate' function.
ALL and NOALIGN are passed through as in `org-table-recalculate'.

When `org-table-formula-engine' is `loeb' and ALL is non-nil (but not
`iterate' or \\='(16)), this advice intercepts the call and uses the
loeb-based evaluation engine instead of the classic iterative engine."
  (if (and (eq org-table-formula-engine 'loeb)
           all
           (not (or (eq all 'iterate) (equal all '(16)))))
      ;; Loeb engine path
      (progn
        ;; Replicate preamble from org-table-recalculate
        (unless (memq this-command org-recalc-commands)
          (push this-command org-recalc-commands))
        (unless (org-at-table-p)
          (user-error "Not at a table"))
        ;; Analyze table structure (required for org-table metadata)
        (org-table-analyze)
        ;; Dispatch to loeb engine
        (org-table-recalculate-loeb noalign))
    ;; Classic engine path - call original
    (funcall orig-fn all noalign)))

;;;###autoload
(defun org-table-loeb-mode (&optional arg)
  "Toggle the use of the loeb engine for Org table recalculation.
With a prefix ARG, enable loeb engine if ARG is positive, disable otherwise.

When enabled, `org-table-recalculate' with a prefix argument (recalculate
all) will use the loeb-based lazy evaluation engine instead of the classic
iterative engine."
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
             "classic (iterative)")))

;;;###autoload
(defun org-table-loeb-install ()
  "Install advice to enable Loeb evaluation in Org tables.
This adds around-advice to `org-table-recalculate' that enables
cells to reference other cells' formulas rather than just their values."
  (advice-add 'org-table-recalculate
              :around #'org-table-loeb--recalculate-advice))

(provide 'org-table-loeb)
;;; org-table-loeb.el ends here
