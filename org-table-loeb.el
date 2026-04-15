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

(defvar org-table-relative-ref-may-cross-hline)
(defvar org-table-duration-custom-format)
(defvar org-table-duration-hour-zero-padding)
(defvar org-table-named-field-locations)
(defvar org-table-dlines)
(defvar org-table-current-ncol)
(defvar org-table-current-begin-pos)
(defvar org-table-formula-create-columns)
(defvar org-recalc-commands)
(defvar org-table-use-standard-references)
(defvar org-table-column-name-regexp)
(defvar org-table-formula-field-format)
(defvar org-calc-default-modes)
(defvar org-ts-regexp)
(defvar org-ts-regexp-inactive)
(defvar org-table-formula-debug)
(defvar org-table-loeb--allow-cycles nil
  "When non-nil, allow circular dependencies during iteration.")
(defvar org-table-loeb--debug-log nil
  "List of debug entries collected during loeb formula evaluation.
Each entry is a plist with keys :cell, :orig, :names, :refs,
:subst, :result, :format, and :final.")

;;; Loeb Core Functions

(defun org-table-loeb--matrix* (fs)
  "Apply loeb to a 2D matrix FS of closures, returning thunked matrix.
Each closure in FS should accept a single argument: the final matrix.
Returns a matrix where each cell is a thunk that, when forced, computes
the cell's value.

FS is a list of rows, where each row is either:
- The symbol `hline' (for horizontal separator lines)
- A list of closures, each of type (final-matrix -> value)"
  (letrec ((go (mapcar
                (lambda (row)
                  (if (eq row 'hline)
                      'hline
                    (mapcar (lambda (cell)
                              (thunk-delay (funcall cell go)))
                            row)))
                fs)))
    go))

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

;;; Dependency Graph and Cycle Detection

(defun org-table-loeb--parse-refs (formula &optional current-row current-col)
  "Parse cell references from FORMULA string.
Returns a list of (row . col) pairs for absolute references.
Handles @R$C, @R1$C1..@R2$C2 ranges, $C (column-only), @R (row-only),
$N..$M (column ranges), and mixed patterns.

CURRENT-ROW and CURRENT-COL provide context for resolving standalone
$C and @R references respectively.  Without these contexts, such
references produce no refs."
  (let ((refs nil)
        (matched-positions nil)  ; List of (start . end) ranges already matched
        (case-fold-search nil))
    (save-match-data
      ;; 1. Match @R1$C1..@R2$C2 range patterns FIRST
      (let ((pos 0))
        (while (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)\\.\\.@\\([0-9]+\\)\\(\\$\\([0-9]+\\)\\)?"
                             formula pos)
          (let* ((r1 (string-to-number (match-string 1 formula)))
                 (c1 (string-to-number (match-string 2 formula)))
                 (r2 (string-to-number (match-string 3 formula)))
                 (c2 (if (match-string 5 formula)
                         (string-to-number (match-string 5 formula))
                       c1)))
            ;; Expand rectangular range to individual cells
            (cl-loop for r from r1 to r2
                     do (cl-loop for c from c1 to c2
                                 do (push (cons r c) refs)))
            ;; Track this position as matched
            (push (cons (match-beginning 0) (match-end 0)) matched-positions)
            (setq pos (match-end 0)))))

      ;; 2. Match $N..$M column-range patterns (not preceded by @digits)
      (when current-row
        (let ((pos 0))
          (while (string-match "\\(?:^\\|[^0-9]\\)\\(\\$\\([0-9]+\\)\\.\\.\\$\\([0-9]+\\)\\)"
                               formula pos)
            (let ((c1 (string-to-number (match-string 2 formula)))
                  (c2 (string-to-number (match-string 3 formula)))
                  (match-start (match-beginning 1)))
              ;; Expand to (current-row . c) for each column
              (cl-loop for c from c1 to c2
                       do (push (cons current-row c) refs))
              ;; Track this position as matched
              (push (cons match-start (match-end 1)) matched-positions)
              (setq pos (match-end 0))))))

      ;; 3. Match individual @R$C patterns (skip already-matched positions)
      (let ((pos 0))
        (while (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)" formula pos)
          (let ((match-start (match-beginning 0))
                (match-end (match-end 0)))
            ;; Only add if not already matched by a range pattern
            (unless (cl-some (lambda (range)
                               (and (>= match-start (car range))
                                    (<= match-end (cdr range))))
                             matched-positions)
              (push (cons (string-to-number (match-string 1 formula))
                          (string-to-number (match-string 2 formula)))
                    refs))
            (setq pos match-end))))

      ;; 4. Match standalone $C patterns (not part of @R$C or $N..$M)
      (when current-row
        (let ((pos 0))
          (while (string-match "\\(?:^\\|[^@0-9]\\)\\$\\([0-9]+\\)\\(?:[^.]\\|$\\)"
                               formula pos)
            (let ((match-start (match-beginning 0))
                  (match-end (match-end 0))
                  (col (string-to-number (match-string 1 formula))))
              ;; Check if this $C is not part of an already-matched pattern
              (unless (cl-some (lambda (range)
                                 (and (>= match-start (car range))
                                      (<= match-end (cdr range))))
                               matched-positions)
                (push (cons current-row col) refs))
              (setq pos (1+ (match-beginning 0)))))))

      ;; 5. Match standalone @R patterns (not followed by $)
      (when current-col
        (let ((pos 0))
          (while (string-match "@\\([0-9]+\\)\\($\\|[^$]\\)" formula pos)
            (let ((match-start (match-beginning 0))
                  (match-end (match-end 1))  ; End of @R, not including the lookahead
                  (row (string-to-number (match-string 1 formula))))
              ;; Check if this @R is not part of an already-matched pattern
              (unless (cl-some (lambda (range)
                                 (and (>= match-start (car range))
                                      (<= match-end (cdr range))))
                               matched-positions)
                (push (cons row current-col) refs))
              (setq pos (match-end 1)))))))

    ;; Remove duplicates and return in original order
    (delete-dups (nreverse refs))))

(defun org-table-loeb--parse-cell-ref (ref)
  "Parse cell reference REF string into (row . col) or nil.
REF should be like \"@1$2\" for a field formula."
  (when (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)" ref)
    (cons (string-to-number (match-string 1 ref))
          (string-to-number (match-string 2 ref)))))

(defun org-table-loeb--make-env (current-row current-col nrows ncols
                                             hline-positions &optional row-map)
  "Build an evaluation environment alist.
CURRENT-ROW and CURRENT-COL identify the cell being evaluated.
NROWS, NCOLS, and HLINE-POSITIONS describe table structure.
ROW-MAP is an optional hash table for logical-to-matrix row mapping."
  (append
   (list (cons :current-row current-row)
         (cons :current-col current-col)
         (cons :nrows nrows)
         (cons :ncols ncols)
         (cons :hline-positions hline-positions))
   (when row-map
     (list (cons :row-map row-map)))))

(defun org-table-loeb--preprocess-formula-safe (formula env)
  "Preprocess FORMULA in ENV, falling back to original on error.
Logs a message when preprocessing fails to aid debugging."
  (condition-case err
      (org-table-loeb--preprocess-formula formula env)
    (error
     (message "org-table-loeb: preprocessing failed for deps: %s"
              (error-message-string err))
     formula)))

(defun org-table-loeb--expand-target-safe (target env0)
  "Expand formula TARGET in ENV0, falling back to original on error.
Logs a message when expansion fails to aid debugging."
  (condition-case err
      (org-table-loeb--expand-formula-target target env0)
    (error
     (message "org-table-loeb: target expansion failed: %s"
              (error-message-string err))
     target)))

(defun org-table-loeb--build-deps (formulas nrows ncols hline-positions &optional row-map env)
  "Build dependency graph from FORMULAS alist.
FORMULAS is an alist of (target . formula-string).
TARGET is either \"@R$C\" for field formulas or \"$C\" for column formulas.
NROWS, NCOLS, and HLINE-POSITIONS provide table context for expanding
special refs.
ROW-MAP is optional hash table mapping logical row numbers to matrix indices.
ENV is optional environment alist with additional context such as
`:special-rows'.
Returns an alist of ((row . col) . list-of-deps)."
  (let ((deps nil)
        (special-rows (alist-get :special-rows env))
        (recalc-rows (alist-get :recalc-rows env))
        (env0 (list (cons :nrows nrows)
                    (cons :ncols ncols)
                    (cons :hline-positions hline-positions))))
    ;; Propagate :preprocessed flag to prevent double name/first-last expansion
    (when (alist-get :preprocessed env)
      (push (cons :preprocessed t) env0))
    (dolist (entry formulas)
      (let* ((target (car entry))
             (formula (cdr entry))
             ;; Parse target - try @R$C first
             (cell (org-table-loeb--parse-cell-ref target)))
        (cond
         ;; Field formula: @R$C (direct absolute reference)
         (cell
          (let* ((current-row (car cell))
                 (current-col (cdr cell))
                 (env (org-table-loeb--make-env
                       current-row current-col nrows ncols
                       hline-positions row-map))
                 (expanded-formula
                  (org-table-loeb--preprocess-formula-safe formula env))
                 (cell-deps (org-table-loeb--parse-refs expanded-formula
                                                        current-row
                                                        current-col)))
            (push (cons cell cell-deps) deps)))
         ;; Expandable field formula: @>$2, @I$3, @<$1, etc.
         ((string-prefix-p "@" target)
          (let* ((expanded-target
                  (org-table-loeb--expand-target-safe target env0))
                 (expanded-cell (org-table-loeb--parse-cell-ref expanded-target)))
            (when expanded-cell
              (let* ((current-row (car expanded-cell))
                     (current-col (cdr expanded-cell))
                     (env (org-table-loeb--make-env
                           current-row current-col nrows ncols
                           hline-positions row-map))
                     (expanded-formula
                      (org-table-loeb--preprocess-formula-safe formula env))
                     (cell-deps (org-table-loeb--parse-refs expanded-formula
                                                            current-row
                                                            current-col)))
                (push (cons expanded-cell cell-deps) deps)))))
         ;; Column formula: $C
         ((string-match "\\$\\([0-9]+\\)" target)
          (let* ((target-col (string-to-number (match-string 1 target)))
                 ;; Collect ALL field formula targets (direct and expandable)
                 ;; to skip cells that have explicit field formulas
                 (field-targets
                  (cl-loop for (tgt . _) in formulas
                           for parsed = (org-table-loeb--parse-cell-ref tgt)
                           if parsed collect parsed
                           else when (string-prefix-p "@" tgt)
                           collect (org-table-loeb--parse-cell-ref
                                    (org-table-loeb--expand-target-safe tgt env0)))))
            ;; Apply column formula to each data row, skipping header rows.
            ;; In Org, column formulas apply only to rows below the first hline.
            ;; If there are no hlines, apply to all rows.
            (let ((first-data-row (if hline-positions
                                      (1+ (car hline-positions))
                                    1)))
              (dotimes (row nrows)
                (let* ((current-row (1+ row)) ; 1-based
                       (current-col target-col)
                       (cell (cons current-row current-col)))
                  ;; Skip header rows above first hline
                  ;; Skip if a field formula already targets this cell
                  ;; Skip special rows (rows where first cell matches [_^!$/])
                  ;; Skip unmarked rows when recalc marks are present
                  (unless (or (< current-row first-data-row)
                              (member cell field-targets)
                              (and special-rows
                                   (gethash current-row special-rows))
                              (and recalc-rows
                                   (not (gethash current-row recalc-rows))))
                    (let* ((env (org-table-loeb--make-env
                                 current-row current-col nrows ncols
                                 hline-positions row-map))
                           (expanded-formula
                            (org-table-loeb--preprocess-formula-safe formula env))
                           (cell-deps (org-table-loeb--parse-refs expanded-formula
                                                                  current-row
                                                                  current-col)))
                      (push (cons cell cell-deps) deps)))))))))))
    deps))

(defun org-table-loeb--tarjan-scc (graph nodes)
  "Find strongly connected components using Tarjan's algorithm.
GRAPH is an alist of (node . list-of-neighbors).
NODES is the list of all nodes.
Returns a list of SCCs, each SCC being a list of nodes.
SCCs with more than one node, or a single node with a self-loop, are cycles."
  (let* ((node-count (length nodes))
         (index-counter 0)
         (stack nil)
         (on-stack (make-hash-table :test 'equal :size node-count))
         (indices (make-hash-table :test 'equal :size node-count))
         (lowlinks (make-hash-table :test 'equal :size node-count))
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
               ;; Resolve indirection: if table-name is an @R$C reference
               (resolved-name
                (if (string-match-p "\\`@[0-9]+\\$[0-9]+" table-name)
                    (condition-case nil
                        (save-match-data
                          (org-table-remote-reference-indirection table-name))
                      (error table-name))
                  table-name))
               (value
                (cond
                 ;; Empty cell after indirection
                 ((or (null resolved-name) (string-empty-p resolved-name))
                  (format "#ERROR:remote-indirection[%s]: empty cell" table-name))
                 ;; Normal case: resolve the remote reference
                 (t
                  (condition-case err
                      (org-table-get-remote-range resolved-name ref)
                    (error
                     ;; Use format that won't match remote() regex to avoid infinite loop
                     (format "#ERROR:remote-failed[%s][%s]: %s"
                             resolved-name ref
                             (error-message-string err))))))))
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

;; Hline Reference Semantics:
;;
;; @I, @II, @III - Refer to the Nth hline in the table. In formula
;; context, this resolves to the first data row AFTER that hline
;; (position + 1), since hlines themselves are not data rows.
;; This matches the practical behavior of the classic org-table engine.
;;
;; In ranges @I..@II:
;;   Start (@I) = first row AFTER the hline (position + 1)
;;   End (@II) = last row BEFORE the hline (= hline position, no +1)
;; This correctly captures "all data rows between two hlines".
;;
;; @-I, @-II - Relative hlines: find the Nth hline BEFORE the
;; current row. Signals error if no such hline exists.
;;
;; @I+N - Offset from hline: row (hline_position + 1 + N).
;; @I-N is also supported for negative offsets.

(defun org-table-loeb--expand-hline-refs
    (formula hline-positions current-row &optional current-col nrows)
  "Expand hline references (@I, @II, etc.) in FORMULA.
HLINE-POSITIONS is a list of logical row numbers where hlines occur.
CURRENT-ROW is used for relative hline references like @-I.
CURRENT-COL is used to add column specifiers to ranges that lack them.
NROWS is the total number of data rows, used to add the imagined final hline.

Per the Org manual, a final hline is imagined at the end of each table
for the sake of references.  This imagined hline is only used for hline
reference resolution, not for header/data boundary detection.

In ranges like @I..@II:
- The START of a range means \"first row after that hline\"
- The END of a range means \"last row before that hline\"
  (= the hline position)"
  (let ((result formula)
        (case-fold-search nil)
        ;; Add imagined final hline at end of table if not already present
        (hline-positions (if (and nrows
                                  (not (eql (car (last hline-positions)) nrows)))
                             (append hline-positions (list nrows))
                           hline-positions)))
    (save-match-data
      ;; Handle @-I, @-II (hlines before current row)
      ;; Resolves to the first row AFTER the hline (position + 1),
      ;; matching standalone @I semantics.
      (while (string-match "@-\\([I]+\\)" result)
        (let* ((hline-count (length (match-string 1 result)))
               ;; Find Nth hline before current row
               (hlines-before (cl-remove-if (lambda (pos) (>= pos current-row))
                                            hline-positions))
               (target-hline (nth (1- hline-count)
                                  (nreverse hlines-before))))
          (if target-hline
              (setq result
                    (replace-match (format "@%d" (1+ target-hline)) t t result))
            (error "Cannot find hline @-%s" (match-string 1 result)))))
      ;; Handle @+I, @+II (hlines after current row)
      ;; Resolves to the first row AFTER the Nth hline below current row.
      (while (string-match "@\\+\\([I]+\\)" result)
        (let* ((hline-count (length (match-string 1 result)))
               ;; Find hlines at or after current row (hline at pos N is
               ;; between row N and N+1, so it is "below" row N)
               (hlines-after (cl-remove-if (lambda (pos) (< pos current-row))
                                           hline-positions))
               (target-hline (nth (1- hline-count) hlines-after)))
          (if target-hline
              (setq result
                    (replace-match (format "@%d" (1+ target-hline)) t t result))
            (error "Cannot find hline @+%s" (match-string 1 result)))))
      ;; First, handle ranges @X..@Y specially
      ;; In a range, start means "first row after hline", end means "last row before hline"
      ;; Column specifiers ($N) are optional - ranges like @I..@II are valid
      ;; When column is missing, use current-col if provided
      (while (string-match "@\\([I]+\\)\\([+-][0-9]+\\)?\\(\\$[0-9]+\\)?\\.\\.@?\\([I]+\\)\\([+-][0-9]+\\)?\\(\\$[0-9]+\\)?" result)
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
      (while (string-match "@\\([I]+\\)\\([+-][0-9]+\\)?\\(?:[^I0-9+-]\\|$\\)" result)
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
Supports multiple < or > for offsets, e.g., @>> means second-to-last row.
References inside remote() calls are not expanded."
  (let ((result formula)
        (case-fold-search nil))
    (save-match-data
      ;; Replace @<, @<<, etc. and @>, @>>, etc., but skip remote() calls
      (let ((pos 0))
        (while (string-match "\\([@$]\\)\\(<+\\|>+\\)\\|\\(remote([^)]+)\\)" result pos)
          (if (match-end 3)
              ;; Remote pattern matched - skip over it
              (setq pos (match-end 0))
            ;; First/last pattern matched - expand as normal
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
                (let ((replacement (format "%s%d" char n)))
                  (setq result (replace-match replacement t t result))
                  (setq pos (+ (match-beginning 0) (length replacement))))))))))
    result))

(defun org-table-loeb--expand-relative-refs
    (formula current-row current-col nrows ncols &optional hline-positions)
  "Expand relative references (@0, @+N, @-N, $0, $+N, $-N) in FORMULA.
CURRENT-ROW and CURRENT-COL specify the evaluation context.
NROWS and NCOLS are table dimensions.
HLINE-POSITIONS is an optional list of logical row numbers where hlines occur."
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
          ;; Check hline crossing when hline-positions are provided
          (when hline-positions
            (let ((crosses-hline
                   (cl-some (lambda (hp)
                              (if (> offset 0)
                                  (and (> hp current-row) (<= hp target-row))
                                (and (< hp current-row) (>= hp target-row))))
                            hline-positions)))
              (when crosses-hline
                (pcase (if (boundp 'org-table-relative-ref-may-cross-hline)
                           org-table-relative-ref-may-cross-hline
                         t)
                  ('error
                   (user-error "Relative reference @%s%s from row %d crosses a hline"
                               sign num current-row))
                  ('nil
                   ;; Clamp: find the nearest hline between current and target
                   (setq target-row
                         (if (> offset 0)
                             ;; Moving down: last row before the hline
                             (1- (car (sort
                                       (cl-remove-if-not
                                        (lambda (hp) (and (> hp current-row)
                                                          (<= hp target-row)))
                                        hline-positions)
                                       #'<)))
                           ;; Moving up: first row after the hline
                           (1+ (car (sort
                                     (cl-remove-if-not
                                      (lambda (hp) (and (< hp current-row)
                                                        (>= hp target-row)))
                                      hline-positions)
                                     #'>))))))
                  (_ nil)))))  ; t or any other value: allow crossing
          (if (or (< target-row 1) (> target-row nrows))
              (error "Relative reference @%+d from row %d points outside table"
                     offset current-row)
            ;; Replace just the @+N or @-N part, not the following character
            (setq result
                  (concat (substring result 0 match-start)
                          (format "@%d" target-row)
                          (substring result (+ match-start match-len)))))))
      ;; Replace $0 with current column number
      ;; Match $0 followed by non-digit or end of string
      (while (string-match "\\$0\\(?:[^0-9]\\|$\\)" result)
        (let ((match-start (match-beginning 0)))
          (setq result
                (concat (substring result 0 match-start)
                        (format "$%d" current-col)
                        (substring result (+ match-start 2))))))
      ;; Replace $+N and $-N with absolute column numbers
      (while (string-match "\\$\\([+-]\\)\\([0-9]+\\)\\(?:[^0-9]\\|$\\)" result)
        (let* ((sign (match-string 1 result))
               (num (match-string 2 result))
               (offset (string-to-number (concat sign num)))
               (target-col (+ current-col offset))
               (match-start (match-beginning 0))
               (match-len (+ 1 (length sign) (length num))))
          (if (or (< target-col 1) (> target-col ncols))
              (error "Relative column reference $%+d from column %d points outside table"
                     offset current-col)
            (setq result
                  (concat (substring result 0 match-start)
                          (format "$%d" target-col)
                          (substring result (+ match-start match-len))))))))
    result))

;;; Formatting and Empty Cell Handling

(defun org-table-loeb--parse-format-spec (formula)
  "Parse FORMULA into (formula-part . `format-spec') cons or (formula . nil).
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
    ;; Post-process: force :force-numbers when duration flags are set
    (let ((result (nreverse flags)))
      (when (and (or (alist-get :time-format result)
                     (alist-get :time-hhmmss result)
                     (alist-get :time-hhmm result))
                 (not (alist-get :force-numbers result)))
        (push (cons :force-numbers t) result))
      result)))

(defun org-table-loeb--handle-empty-value (value flags &optional formula-type)
  "Handle empty VALUE string according to FLAGS and FORMULA-TYPE.
FLAGS is an alist from `org-table-loeb--parse-format-flags'.
FORMULA-TYPE is either `calc' (default) or `lisp'.
Returns:
  For Calc formulas:
  - \"nan\" if empty and :keep-empty flag is set
  - \"0\" if empty otherwise
  For Lisp formulas:
  - \"\" (empty string) if empty, unless :force-numbers is set
  - \"0\" if empty and :force-numbers flag is set
  - original VALUE otherwise"
  (if (and (stringp value)
           (or (string-empty-p value)
               (not (string-match-p "\\S-" value))))
      (if (eq formula-type 'lisp)
          ;; Lisp formula empty handling
          (cond
           ((alist-get :force-numbers flags) "0")
           (t ""))
        ;; Calc formula empty handling (default)
        (cond
         ((alist-get :keep-empty flags) "nan")
         (t "0")))
    value))

(cl-defun org-table-loeb--format-result (result flags)
  "Format RESULT according to format FLAGS.
FLAGS is an alist from `org-table-loeb--parse-format-flags'.
Returns formatted string."
  (if (null flags)
      (let ((value result))
        ;; Deactivate active timestamps even with no format flags
        (when (and (bound-and-true-p org-ts-regexp)
                   (string-match-p org-ts-regexp value))
          (setq value (replace-regexp-in-string
                       org-ts-regexp "[\\1]" value)))
        (if (and (bound-and-true-p org-table-formula-field-format)
                 (not (string= org-table-formula-field-format "%s")))
            (format org-table-formula-field-format value)
          value))
    (let ((value result))
      ;; f-1 sentinel: preserve empty results
      (when (eql (alist-get :fixed-point flags) -1)
        (when (or (string-empty-p value)
                  (string= value "0"))
          (cl-return-from org-table-loeb--format-result "")))

      ;; Handle literal flag (return as-is)
      (when (alist-get :literal flags)
        (cl-return-from org-table-loeb--format-result value))

      ;; Apply time formatting (convert seconds back to time string)
      (when-let ((time-flag (or (and (alist-get :time-hhmm flags) :time-hhmm)
                                (and (alist-get :time-hhmmss flags) :time-hhmmss)
                                (and (alist-get :time-format flags) :time-format))))
        (unless (string-empty-p value)
          (setq value (org-table-loeb--seconds-to-time value time-flag))))

      ;; Apply printf-style formatting
      (when-let ((printf-fmt (alist-get :printf-format flags)))
        (condition-case nil
            (setq value (format printf-fmt (string-to-number value)))
          (error value))) ; Keep original on format error

      ;; Apply fixed-point formatting
      (when-let ((decimals (alist-get :fixed-point flags)))
        (unless (< decimals 0)
          (condition-case nil
              (setq value (format (format "%%.%df" decimals)
                                  (string-to-number value)))
            (error value))))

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

      ;; Deactivate active timestamps in results
      (when (bound-and-true-p org-ts-regexp)
        (when (string-match-p org-ts-regexp value)
          (setq value (replace-regexp-in-string
                       org-ts-regexp "[\\1]" value))))
      ;; Apply global field format wrapper (e.g., "~%s~")
      (when (and (bound-and-true-p org-table-formula-field-format)
                 (not (string= org-table-formula-field-format "%s")))
        (setq value (format org-table-formula-field-format value)))
      value)))

(defun org-table-loeb--normalize-timestamps (form)
  "Normalize timestamps in FORM for Calc evaluation.
Activate inactive timestamps and normalize to C locale."
  ;; Activate inactive timestamps for Calc parsing
  (when (bound-and-true-p org-ts-regexp-inactive)
    (setq form (replace-regexp-in-string
                org-ts-regexp-inactive "<\\1>" form)))
  ;; Normalize active timestamps to C locale
  (when (bound-and-true-p org-ts-regexp)
    (setq form (replace-regexp-in-string
                org-ts-regexp
                (lambda (ts)
                  (let ((system-time-locale "C"))
                    (condition-case nil
                        (format-time-string
                         (org-time-stamp-format
                          (string-match-p "[0-9]\\{1,2\\}:[0-9]\\{2\\}" ts))
                         (save-match-data (org-time-string-to-time ts)))
                      (error ts))))
                form t t)))
  form)

(defun org-table-loeb--coerce-lisp-value (value flags)
  "Coerce cell VALUE for use in a Lisp formula according to FLAGS.
With :force-numbers flag, convert to number (non-numeric becomes 0).
With :literal flag, return value as-is.
Default: return value as string."
  (cond
   ((alist-get :force-numbers flags)
    (if (and (stringp value)
             (not (string-empty-p value))
             (string-match-p "\\`-?[0-9]*\\.?[0-9]+\\(?:[eE][+-]?[0-9]+\\)?\\'" value))
        (string-to-number value)
      0))
   (t value)))

(defun org-table-loeb--time-to-seconds (time-str)
  "Convert TIME-STR in HH:MM or HH:MM:SS format to total seconds.
Returns the number as a string for use in calc expressions.
Non-time strings are returned unchanged."
  (cond
   ((string-match "\\`\\(-?\\)\\([0-9]+\\):\\([0-9]+\\):\\([0-9]+\\)\\'" time-str)
    (let ((sign (if (string= (match-string 1 time-str) "-") -1 1))
          (h (string-to-number (match-string 2 time-str)))
          (m (string-to-number (match-string 3 time-str)))
          (s (string-to-number (match-string 4 time-str))))
      (number-to-string (* sign (+ (* h 3600) (* m 60) s)))))
   ((string-match "\\`\\(-?\\)\\([0-9]+\\):\\([0-9]+\\)\\'" time-str)
    (let ((sign (if (string= (match-string 1 time-str) "-") -1 1))
          (h (string-to-number (match-string 2 time-str)))
          (m (string-to-number (match-string 3 time-str))))
      (number-to-string (* sign (+ (* h 3600) (* m 60))))))
   (t time-str)))

(defun org-table-loeb--seconds-to-time (seconds-str format-flag)
  "Convert SECONDS-STR to time format based on FORMAT-FLAG.
FORMAT-FLAG is one of :time-format (t flag), :time-hhmmss (T flag),
or :time-hhmm (U flag).
For t flag: uses `org-table-duration-custom-format' if bound.
For T/U flags: uses `org-table-duration-hour-zero-padding' for hour padding."
  (let* ((secs (string-to-number seconds-str))
         (sign (if (< secs 0) "-" ""))
         (secs (abs secs))
         (h (/ secs 3600))
         (m (/ (mod secs 3600) 60))
         (s (mod secs 60)))
    (cond
     ;; t flag: check org-table-duration-custom-format
     ((eq format-flag :time-format)
      (let ((fmt (if (boundp 'org-table-duration-custom-format)
                     org-table-duration-custom-format
                   'hours)))
        (concat sign
                (cond
                 ((eq fmt 'minutes) (format "%.1f" (/ secs 60.0)))
                 ((eq fmt 'seconds) (format "%d" (round secs)))
                 ((eq fmt 'days) (format "%.3f" (/ secs 86400.0)))
                 ((null fmt)
                  ;; nil format: use HH:MM:SS
                  (format "%d:%02d:%02d" h m s))
                 (t ; 'hours or default
                  (format "%.2f" (/ secs 3600.0)))))))
     ;; T flag: HH:MM:SS with optional zero-padding
     ((eq format-flag :time-hhmmss)
      (let ((pad (and (boundp 'org-table-duration-hour-zero-padding)
                      org-table-duration-hour-zero-padding)))
        (concat sign
                (if pad
                    (format "%02d:%02d:%02d" h m s)
                  (format "%d:%02d:%02d" h m s)))))
     ;; U flag: HH:MM with optional zero-padding
     ((eq format-flag :time-hhmm)
      (let ((pad (and (boundp 'org-table-duration-hour-zero-padding)
                      org-table-duration-hour-zero-padding)))
        (concat sign
                (if pad
                    (format "%02d:%02d" h m)
                  (format "%d:%02d" h m))))))))

;;; Formula Evaluation

(defun org-table-loeb--format-ref (row col &optional force-numbers)
  "Format a cell reference accessor call for ROW and COL.
When FORCE-NUMBERS is non-nil, wrap with numeric coercion."
  (if force-numbers
      (format "(org-table-loeb--coerce-lisp-value (org-table-loeb--get %s %s the-matrix the-row-map) the-format-flags)"
              row col)
    (format "(org-table-loeb--get %s %s the-matrix the-row-map)" row col)))

(defun org-table-loeb--substitute-refs (formula env &optional flags)
  "Substitute cell references in FORMULA with accessor forms.
ENV contains the evaluation context.
FLAGS is an optional parsed format flags alist.  When the :force-numbers
flag is set, references are wrapped to convert values to numbers."
  (let ((result formula)
        (force-numbers (alist-get :force-numbers flags))
        (case-fold-search nil))
    ;; Replace @R$C with (org-table-loeb--get R C the-matrix the-row-map)
    (save-match-data
      (while (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)" result)
        (let ((row (match-string 1 result))
              (col (match-string 2 result)))
          (setq result
                (replace-match
                 (org-table-loeb--format-ref row col force-numbers)
                 t t result)))))
    ;; Replace $C (column reference in current row context)
    (let ((current-row (alist-get :current-row env 1)))
      (save-match-data
        (while (string-match "\\$\\([0-9]+\\)" result)
          (let ((col (match-string 1 result)))
            (setq result
                  (replace-match
                   (org-table-loeb--format-ref current-row col force-numbers)
                   t t result))))))
    result))

(defun org-table-loeb--filter-range-values (values flags &optional lisp-p)
  "Filter empty VALUES from range according to FLAGS.
If LISP-P is non-nil, use Lisp-appropriate empty representations.
With no flags (nil), empty cells are suppressed (default behavior).
With :keep-empty flag (E), empty cells are kept as nan/empty string.
Note: The N flag (force-numbers) does NOT affect range filtering.
In Org, N only converts non-numeric individual cell refs to 0."
  (let ((result nil))
    (dolist (v values (nreverse result))
      (if (and (stringp v)
               (not (string-match-p "\\S-" v)))
          ;; Empty cell
          (cond
           ((alist-get :keep-empty flags)
            (push (if lisp-p "" "nan") result))
           ;; Default (including N flag): suppress (don't push)
           )
        ;; Non-empty: keep as-is
        (push v result)))))

(defun org-table-loeb--collect-col-range (start-col end-col row matrix row-map)
  "Collect cell values for columns START-COL to END-COL in ROW.
MATRIX is the table data and ROW-MAP maps logical rows to indices.
Return a list of raw forced values."
  (let ((values nil)
        (matrix-idx (gethash row row-map)))
    (when matrix-idx
      (let ((matrix-row (nth matrix-idx matrix)))
        (cl-loop for c from start-col to end-col
                 do (push (thunk-force (nth (1- c) matrix-row)) values))))
    (nreverse values)))

(defun org-table-loeb--collect-row-range (start-row end-row col matrix row-map)
  "Collect cell values for rows START-ROW to END-ROW in COL.
MATRIX is the table data and ROW-MAP maps logical rows to indices.
Return a list of raw forced values."
  (let ((values nil))
    (cl-loop for r from start-row to end-row
             for matrix-idx = (gethash r row-map)
             when matrix-idx
             do (let ((matrix-row (nth matrix-idx matrix)))
                  (push (thunk-force (nth (1- col) matrix-row)) values)))
    (nreverse values)))

(defun org-table-loeb--collect-rect-range (start-row start-col end-row end-col matrix row-map)
  "Collect values for the rectangle (START-ROW,START-COL) to (END-ROW,END-COL).
MATRIX is the table data and ROW-MAP maps logical rows to indices.
Return a list of raw forced values, row-by-row."
  (let ((values nil))
    (cl-loop for r from start-row to end-row
             for matrix-idx = (gethash r row-map)
             when matrix-idx
             do (let ((matrix-row (nth matrix-idx matrix)))
                  (cl-loop for c from start-col to end-col
                           do (push (thunk-force (nth (1- c) matrix-row)) values))))
    (nreverse values)))

(defun org-table-loeb--format-range-values (values flags &optional lisp-p)
  "Filter VALUES through FLAGS and format for Calc or Lisp.
When LISP-P is non-nil, return a filtered list.
Otherwise, return a Calc vector string like \"[val1, val2, val3]\"."
  (let ((filtered (org-table-loeb--filter-range-values values flags lisp-p)))
    (if lisp-p
        filtered
      (format "[%s]" (mapconcat #'identity filtered ", ")))))

(defun org-table-loeb--expand-col-range (start-col end-col row matrix row-map &optional flags lisp-p)
  "Expand a column range from START-COL to END-COL in ROW from MATRIX.
ROW-MAP maps logical row numbers to matrix indices (0-based).
FLAGS is optional format flags alist for empty cell handling.
When LISP-P is non-nil, return a list; otherwise a Calc vector string."
  (org-table-loeb--format-range-values
   (org-table-loeb--collect-col-range start-col end-col row matrix row-map)
   flags lisp-p))

(defun org-table-loeb--expand-row-range (start-row end-row col matrix row-map &optional flags lisp-p)
  "Expand a row range from START-ROW to END-ROW in COL from MATRIX.
ROW-MAP maps logical row numbers to matrix indices (0-based).
FLAGS is optional format flags alist for empty cell handling.
When LISP-P is non-nil, return a list; otherwise a Calc vector string."
  (org-table-loeb--format-range-values
   (org-table-loeb--collect-row-range start-row end-row col matrix row-map)
   flags lisp-p))

(defun org-table-loeb--expand-rect-range (start-row start-col end-row end-col matrix row-map &optional flags lisp-p)
  "Expand a rectangular range from (START-ROW,START-COL) to (END-ROW,END-COL).
MATRIX is the table data.  ROW-MAP maps logical row numbers to 0-based indices.
FLAGS is optional format flags alist for empty cell handling.
When LISP-P is non-nil, return a list; otherwise a Calc vector string."
  (org-table-loeb--format-range-values
   (org-table-loeb--collect-rect-range start-row start-col end-row end-col matrix row-map)
   flags lisp-p))

(defun org-table-loeb--substitute-ranges (formula current-row)
  "Substitute range references in FORMULA.
CURRENT-ROW is used for column-only ranges.
Handles: @R$C..@R$C (rect), $C..$C (cols in row), @R$C..@R$C (rows in col)."
  (let ((result formula))
    (save-match-data
      ;; Handle @R1$C1..@R2$C2 (rectangular range); right-side $C is optional
      (while (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)\\.\\.@\\([0-9]+\\)\\(\\$\\([0-9]+\\)\\)?" result)
        (let* ((r1 (match-string 1 result))
               (c1 (match-string 2 result))
               (r2 (match-string 3 result))
               (c2 (or (match-string 5 result) c1)))
          (setq result
                (replace-match
                 (if (string= c1 c2)
                     ;; Same column = row range
                     (format "(org-table-loeb--expand-row-range %s %s %s the-matrix the-row-map the-format-flags)"
                             r1 r2 c1)
                   ;; Different columns = rectangular range
                   (format "(org-table-loeb--expand-rect-range %s %s %s %s the-matrix the-row-map the-format-flags)"
                           r1 c1 r2 c2))
                 t t result))))
      ;; Handle $N..$M (column range in current row)
      (while (string-match "\\$\\([0-9]+\\)\\.\\.\\$\\([0-9]+\\)" result)
        (let ((start-col (match-string 1 result))
              (end-col (match-string 2 result)))
          (setq result
                (replace-match
                 (format "(org-table-loeb--expand-col-range %s %s %d the-matrix the-row-map the-format-flags)"
                         start-col end-col current-row)
                 t t result)))))
    result))

(defun org-table-loeb--substitute-ranges-lisp (formula current-row flags)
  "Substitute range references in FORMULA for Lisp evaluation.
CURRENT-ROW is used for column-only ranges.
FLAGS is the parsed format flags alist.
Produces Lisp list expressions instead of Calc vector strings."
  (let ((result formula)
        (force-numbers (alist-get :force-numbers flags)))
    (save-match-data
      ;; Handle @R1$C1..@R2$C2 (rectangular range); right-side $C is optional
      (while (string-match "@\\([0-9]+\\)\\$\\([0-9]+\\)\\.\\.@\\([0-9]+\\)\\(\\$\\([0-9]+\\)\\)?" result)
        (let* ((r1 (match-string 1 result))
               (c1 (match-string 2 result))
               (r2 (match-string 3 result))
               (c2 (or (match-string 5 result) c1)))
          (setq result
                (replace-match
                 (if (string= c1 c2)
                     ;; Same column = row range
                     (if force-numbers
                         (format "(mapcar (lambda (v) (org-table-loeb--coerce-lisp-value v the-format-flags)) (org-table-loeb--expand-row-range %s %s %s the-matrix the-row-map the-format-flags t))"
                                 r1 r2 c1)
                       (format "(org-table-loeb--expand-row-range %s %s %s the-matrix the-row-map the-format-flags t)"
                               r1 r2 c1))
                   ;; Different columns = rectangular range
                   (if force-numbers
                       (format "(mapcar (lambda (v) (org-table-loeb--coerce-lisp-value v the-format-flags)) (org-table-loeb--expand-rect-range %s %s %s %s the-matrix the-row-map the-format-flags t))"
                               r1 c1 r2 c2)
                     (format "(org-table-loeb--expand-rect-range %s %s %s %s the-matrix the-row-map the-format-flags t)"
                             r1 c1 r2 c2)))
                 t t result))))
      ;; Handle $N..$M (column range in current row)
      (while (string-match "\\$\\([0-9]+\\)\\.\\.\\$\\([0-9]+\\)" result)
        (let ((start-col (match-string 1 result))
              (end-col (match-string 2 result)))
          (setq result
                (replace-match
                 (if force-numbers
                     (format "(mapcar (lambda (v) (org-table-loeb--coerce-lisp-value v the-format-flags)) (org-table-loeb--expand-col-range %s %s %d the-matrix the-row-map the-format-flags t))"
                             start-col end-col current-row)
                   (format "(org-table-loeb--expand-col-range %s %s %d the-matrix the-row-map the-format-flags t)"
                           start-col end-col current-row))
                 t t result)))))
    result))

(defun org-table-loeb--preprocess-formula (formula env)
  "Preprocess FORMULA by expanding all special references.
ENV contains evaluation context including :current-row, :current-col,
:nrows, :ncols, :hline-positions.

When ENV contains `:preprocessed' with a non-nil value, steps 2
\(substitute-names) and 3 (expand first/last) are skipped because
`org-table-loeb--preprocess-stored-formulas' has already applied them
to the RHS.

Returns formula with special references expanded to absolute @R$C form.

Processing order:
1. Convert Excel-style refs (A3 -> @3$1) if enabled
2. Substitute named fields ($NAME, @NAME) [skipped when preprocessed]
3. Expand first/last references (@<, @>, $<, $>) [skipped when preprocessed]
4. Expand remote references (remote(table, ref))
5. Expand hline references (@I, @II, @-I)
6. Expand relative references (@+N, @-N)"
  (let* ((current-row (alist-get :current-row env 1))
         (current-col (alist-get :current-col env 1))
         (nrows (alist-get :nrows env))
         (ncols (alist-get :ncols env))
         (hline-positions (alist-get :hline-positions env))
         (preprocessed (alist-get :preprocessed env))
         (result formula))
    ;; Step 1: Convert Excel-style references (A3 -> @3$1)
    ;; Only if org-table-use-standard-references is set
    (when (and (boundp 'org-table-use-standard-references)
               org-table-use-standard-references)
      (setq result (org-table-convert-refs-to-rc result)))
    ;; Step 2: Substitute named fields
    ;; This uses org-table-column-names and org-table-local-parameters
    ;; which are set by org-table-analyze
    ;; Only call if org-table-column-name-regexp is set (i.e., table was analyzed)
    ;; Skip when preprocessed - already applied by preprocess-stored-formulas
    (unless preprocessed
      (when (bound-and-true-p org-table-column-name-regexp)
        (setq result (org-table-formula-substitute-names result))))
    ;; Step 3: Expand first/last references (@<, @>, $<, $>)
    ;; Skip when preprocessed - already applied by preprocess-stored-formulas
    (unless preprocessed
      (setq result (org-table-loeb--expand-first-last-refs result nrows ncols)))
    ;; Step 4: Expand remote references
    (setq result (org-table-loeb--expand-remote-refs result))
    ;; Step 5: Expand hline references (@I, @II, @-I)
    ;; Pass current-col so ranges without column specifiers get the target column
    ;; Pass nrows so imagined final hline can be added for reference resolution
    (setq result (org-table-loeb--expand-hline-refs result hline-positions current-row current-col nrows))
    ;; Step 6: Expand relative references (@+N, @-N)
    (setq result (org-table-loeb--expand-relative-refs result current-row current-col nrows ncols hline-positions))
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
         (has-time-flags (or (alist-get :time-format format-flags)
                             (alist-get :time-hhmmss format-flags)
                             (alist-get :time-hhmm format-flags)))
         (calc-modes
          (let ((modes (if (boundp 'org-calc-default-modes)
                           (copy-sequence org-calc-default-modes)
                         nil)))
            (when (alist-get :precision format-flags)
              (setq modes (plist-put modes 'calc-internal-prec
                                     (alist-get :precision format-flags))))
            (when (alist-get :calc-degrees format-flags)
              (setq modes (plist-put modes 'calc-angle-mode 'deg)))
            (when (alist-get :calc-radians format-flags)
              (setq modes (plist-put modes 'calc-angle-mode 'rad)))
            (when (alist-get :calc-fractions format-flags)
              (setq modes (plist-put modes 'calc-prefer-frac t)))
            (when (alist-get :calc-symbolic format-flags)
              (setq modes (plist-put modes 'calc-symbolic-mode t)))
            (when (alist-get :calc-units format-flags)
              (setq modes (plist-put modes 'calc-simplify-mode 'units)))
            (when-let ((n (alist-get :fixed-point format-flags)))
              (setq modes (plist-put modes 'calc-float-format (list 'fix n))))
            (when-let ((n (alist-get :scientific format-flags)))
              (setq modes (plist-put modes 'calc-float-format (list 'sci n))))
            (when-let ((n (alist-get :engineering format-flags)))
              (setq modes (plist-put modes 'calc-float-format (list 'eng n))))
            (when-let ((n (alist-get :normal-float format-flags)))
              (setq modes (plist-put modes 'calc-float-format (list 'float n))))
            modes))
         (force-numbers (alist-get :force-numbers format-flags))
         (current-col (alist-get :current-col env 1))
         ;; Substitute @# and $# with current row/column numbers
         ;; Per the manual, this is done for both Calc and Lisp formulas
         (formula-with-rowcol
          (replace-regexp-in-string
           "\\$#" (number-to-string current-col)
           (replace-regexp-in-string
            "@#" (number-to-string current-row) formula-part)))
         ;; First preprocess special refs, then expand ranges, then substitute cell refs
         (preprocessed (org-table-loeb--preprocess-formula formula-with-rowcol env))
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
                             (fn-type (match-string 1))  ; Capture before eval destroys match data
                             ;; Use cl-progv to establish lexical bindings
                             (value (save-match-data
                                      (cl-progv '(the-matrix the-row-map the-format-flags)
                                          (list the-matrix the-row-map format-flags)
                                        (eval (read expr) t))))
                             ;; Compute replacement inside save-match-data since
                             ;; time-to-seconds and other functions use string-match
                             ;; which would clobber the re-search-forward match data
                             (replacement
                              (save-match-data
                                ;; Handle empty values according to format flags
                                (setq value (org-table-loeb--handle-empty-value value format-flags))
                                ;; Convert time values to seconds when time flags are set
                                (when (and has-time-flags
                                           (not (string-empty-p value)))
                                  ;; For vectors (ranges), convert each element
                                  (if (string-prefix-p "[" value)
                                      (setq value
                                            (format "[%s]"
                                                    (mapconcat
                                                     (lambda (v)
                                                       (org-table-loeb--time-to-seconds (string-trim v)))
                                                     (split-string (substring value 1 -1) ",")
                                                     ", ")))
                                    ;; For individual values
                                    (setq value (org-table-loeb--time-to-seconds value))))
                                ;; N flag: coerce non-numeric values to 0 for Calc
                                ;; But NOT for range results (which are already vectors)
                                (when (and force-numbers (string= fn-type "get"))
                                  (setq value (number-to-string (string-to-number value))))
                                (if (string= fn-type "get")
                                    ;; Individual field: wrap in parens for Calc parse safety
                                    (if (and (stringp value)
                                             (not (string-empty-p value))
                                             (string-match-p "\\S-" value))
                                        (format "(%s)" value)
                                      (if (alist-get :keep-empty format-flags)
                                          "nan"
                                        "(0)"))
                                  ;; Range result: already a Calc vector, no wrapping
                                  (format "%s" value)))))
                        (replace-match replacement t t)))
                    (buffer-string)))
                 (refs-with-ts (org-table-loeb--normalize-timestamps
                                refs-resolved))
                 (result (calc-eval (cons refs-with-ts calc-modes)
                                    (when (and force-numbers
                                               (not (alist-get :keep-empty format-flags)))
                                      'num)))
                 (final-value
                  ;; calc-eval returns a list (position "error") on parse errors
                  (if (listp result)
                      (format "#ERROR: %s" (cadr result))
                    ;; Apply formatting to successful result
                    (org-table-loeb--format-result
                     result
                     (if (plist-get calc-modes 'calc-float-format)
                         ;; Calc already formatted the result; strip numeric format flags
                         (cl-remove-if (lambda (pair)
                                         (memq (car pair) '(:fixed-point :scientific
                                                                         :engineering :normal-float)))
                                       format-flags)
                       format-flags)))))
            (when (bound-and-true-p org-table-formula-debug)
              (push (list :cell (format "@%d$%d" current-row current-col)
                          :orig formula
                          :names preprocessed
                          :refs substituted
                          :subst refs-resolved
                          :result (if (listp result)
                                      (format "#ERROR: %s" (cadr result))
                                    result)
                          :format (or format-spec "NONE")
                          :final final-value)
                    org-table-loeb--debug-log))
            final-value)
        (error
         (format "#ERROR: %s" (error-message-string err)))))))

(defun org-table-loeb--in-quoted-context-p (str pos)
  "Return non-nil if position POS in STR is inside a quoted list.
Looks backward from POS for a \\=' that opens a quoted form
containing POS."
  (let ((i (1- pos))
        (depth 0))
    ;; Walk backwards counting parens to find the quoting point
    (cl-block nil
      (while (>= i 0)
        (let ((ch (aref str i)))
          (cond
           ((= ch ?\)) (cl-incf depth))
           ((= ch ?\()
            (cl-decf depth)
            (when (and (< depth 0)
                       (> i 0)
                       (= (aref str (1- i)) ?'))
              (cl-return t)))))
        (cl-decf i)))))

(defun org-table-loeb--resolve-lisp-range (type args matrix row-map)
  "Resolve a single range expansion of TYPE with ARGS.
TYPE is \"col\", \"row\", or \"rect\".
ARGS is a list of numeric arguments.
MATRIX is the table data and ROW-MAP maps logical rows to indices.
Return a list of string values from the range."
  (pcase type
    ("col" (apply #'org-table-loeb--expand-col-range
                  (append args (list matrix row-map nil t))))
    ("row" (apply #'org-table-loeb--expand-row-range
                  (append args (list matrix row-map nil t))))
    ("rect" (apply #'org-table-loeb--expand-rect-range
                   (append args (list matrix row-map nil t))))))

(defun org-table-loeb--resolve-lisp-ranges (formula-str matrix row-map format-flags)
  "Eagerly resolve range expansions in FORMULA-STR to space-separated values.
Only resolve those that appear inside quoted lists (preceded by \\='),
where eval would not reach them.  Unquoted ones are left for eval to handle.
MATRIX, ROW-MAP, and FORMAT-FLAGS are the runtime evaluation context."
  (let ((result formula-str)
        (pos 0))
    ;; Layer 1: mapcar-wrapped calls (must come first to avoid partial matches)
    ;; These appear when force-numbers is active
    (while (string-match
            "(mapcar (lambda (v) (org-table-loeb--coerce-lisp-value v the-format-flags)) (org-table-loeb--expand-\\(col\\|row\\|rect\\)-range \\([0-9 ]+\\)the-matrix the-row-map the-format-flags t))"
            result pos)
      ;; Capture match positions and data BEFORE calling any functions
      ;; that might clobber match data
      (let* ((match-begin (match-beginning 0))
             (match-end (match-end 0))
             (type (match-string 1 result))
             (args-str (match-string 2 result)))
        ;; Only resolve if inside a quoted list
        (if (org-table-loeb--in-quoted-context-p result match-begin)
            (let* ((args (mapcar #'string-to-number
                                 (split-string (string-trim args-str))))
                   (values (org-table-loeb--resolve-lisp-range
                            type args matrix row-map))
                   (coerced (mapcar (lambda (v)
                                      (org-table-loeb--coerce-lisp-value v format-flags))
                                    values))
                   (replacement (mapconcat (lambda (v) (format "%s" v)) coerced " ")))
              ;; Replace just the call, keeping surrounding structure
              (setq result (concat (substring result 0 match-begin)
                                   replacement
                                   (substring result match-end)))
              (setq pos (+ match-begin (length replacement))))
          ;; Not in quoted context: skip this match
          (setq pos match-end))))
    ;; Layer 2: plain calls (without mapcar wrapping)
    (setq pos 0)
    (while (string-match
            "(org-table-loeb--expand-\\(col\\|row\\|rect\\)-range \\([0-9 ]+\\)the-matrix the-row-map\\(?: the-format-flags\\)? t)"
            result pos)
      (let* ((match-begin (match-beginning 0))
             (match-end (match-end 0))
             (type (match-string 1 result))
             (args-str (match-string 2 result)))
        ;; Only resolve if inside a quoted list
        (if (org-table-loeb--in-quoted-context-p result match-begin)
            (let* ((args (mapcar #'string-to-number
                                 (split-string (string-trim args-str))))
                   (values (org-table-loeb--resolve-lisp-range
                            type args matrix row-map))
                   (replacement (mapconcat #'prin1-to-string values " ")))
              ;; Replace just the call, keeping surrounding structure
              (setq result (concat (substring result 0 match-begin)
                                   replacement
                                   (substring result match-end)))
              (setq pos (+ match-begin (length replacement))))
          ;; Not in quoted context: skip this match
          (setq pos match-end))))
    result))

(defun org-table-loeb--make-lisp-evaluator (formula env)
  "Create evaluator function for Lisp FORMULA with ENV context.
Lisp formulas start with \\='( and are evaluated directly."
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
         (with-ranges (org-table-loeb--substitute-ranges-lisp preprocessed current-row format-flags))
         (substituted (org-table-loeb--substitute-refs with-ranges env format-flags))
         (the-row-map (alist-get :row-map env)))
    ;; Return a closure that captures the-row-map and format-flags lexically
    (lambda (the-matrix)
      (condition-case err
          ;; Use cl-progv to establish lexical bindings for evaluation
          (let* ((resolved (org-table-loeb--resolve-lisp-ranges
                            substituted the-matrix the-row-map format-flags))
                 (result (format "%s" (cl-progv '(the-matrix the-row-map the-format-flags)
                                          (list the-matrix the-row-map format-flags)
                                        (eval (read resolved) t))))
                 (final-value (org-table-loeb--format-result result format-flags)))
            (when (bound-and-true-p org-table-formula-debug)
              (push (list :cell (format "@%d$%d" current-row current-col)
                          :orig formula
                          :names preprocessed
                          :refs substituted
                          :subst resolved
                          :result result
                          :format (or format-spec "NONE")
                          :final final-value)
                    org-table-loeb--debug-log))
            final-value)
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
    (setq result (org-table-loeb--expand-hline-refs result hline-positions 1 nil nrows))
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
         (hline-positions (alist-get :hline-positions env))
         (special-rows (alist-get :special-rows env))
         (recalc-rows (alist-get :recalc-rows env))
         (cycle-cells (alist-get :cycle-cells env))
         ;; Column formulas skip header rows (above first hline)
         (first-data-row (if hline-positions
                             (1+ (car hline-positions))
                           1))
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
                   ;; Column formula (skip header rows, special rows,
                   ;; and unmarked rows when recalc marks are present)
                   (when (and (>= row first-data-row)
                              (not (and special-rows
                                        (gethash row special-rows)))
                              (not (and recalc-rows
                                        (not (gethash row recalc-rows)))))
                     (cdr (assoc col-key formulas))))))
    (cond
     ;; If this cell is in a cycle during iteration, return the initial value
     ((and cycle-cells (gethash (cons row col) cycle-cells) formula)
      (lambda (_matrix) value))
     (formula
      (let ((env-with-pos (cons (cons :current-row row)
                                (cons (cons :current-col col) env))))
        (if (string-prefix-p "'(" formula)
            (org-table-loeb--make-lisp-evaluator formula env-with-pos)
          (org-table-loeb--make-calc-evaluator formula env-with-pos))))
     ;; No formula - just return the literal value
     (t (lambda (_matrix) value)))))

;;; Main Entry Point

(defun org-table-loeb--parse-formulas (tblfm-string)
  "Parse TBLFM-STRING into an alist of (target . formula).
TARGET is either \"@R$C\" for field formulas or \"$C\" for column formulas.

This function is retained for the programmatic API only.  The main
recalculation path uses `org-table-get-stored-formulas' followed by
`org-table-loeb--preprocess-stored-formulas'."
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
  (let ((row-map (make-hash-table :test 'eql))
        (logical-row 0)
        (matrix-idx 0))
    (dolist (row table)
      (unless (eq row 'hline)
        (cl-incf logical-row)
        (puthash logical-row matrix-idx row-map))
      (cl-incf matrix-idx))
    row-map))

(defun org-table-loeb--compute-special-rows (table)
  "Compute hash table of special row numbers in TABLE.
Special rows are those where the first cell matches the pattern
for Org table special rows: rows starting with `_', `^', `!', `$',
or `/'.  These rows are skipped by column formulas.
Returns a hash table mapping logical row numbers to t."
  (let ((special-rows (make-hash-table :test 'eql))
        (logical-row 0))
    (dolist (row table)
      (unless (eq row 'hline)
        (cl-incf logical-row)
        (when (and (listp row)
                   (car row)
                   (stringp (car row))
                   (string-match-p "\\` *[_^!$/] *\\'" (car row)))
          (puthash logical-row t special-rows))))
    special-rows))

(defun org-table-loeb--compute-recalc-rows (table)
  "Return hash of recalculate-target row numbers in TABLE, or nil.
When any row's first cell contains a special marker (one of ! $ ^ _ # *),
the table enters marked mode where column formulas only apply to
rows having # or *.  Return a hash table mapping those row numbers to t,
or nil if no special row markers are present (meaning all rows recalculate)."
  (let ((has-marks nil)
        (recalc-rows (make-hash-table :test 'eql))
        (logical-row 0))
    (dolist (row table)
      (unless (eq row 'hline)
        (cl-incf logical-row)
        (when (and (listp row)
                   (car row)
                   (stringp (car row)))
          (let ((first-cell (car row)))
            (when (string-match-p "\\` *[!$^_#*] *\\'" first-cell)
              (setq has-marks t)
              (when (string-match-p "\\` *[#*] *\\'" first-cell)
                (puthash logical-row t recalc-rows)))))))
    (when has-marks recalc-rows)))

(defun org-table-loeb--max-formula-column (formulas)
  "Return the maximum column number targeted by any formula in FORMULAS.
FORMULAS is an alist of (target . formula-string).
Returns nil if no column targets are found."
  (let ((max-col nil))
    (dolist (entry formulas)
      (let ((target (car entry)))
        (when (string-match "\\`\\$\\([0-9]+\\)\\'" target)
          (let ((col (string-to-number (match-string 1 target))))
            (setq max-col (if max-col (max max-col col) col))))))
    max-col))

(defun org-table-loeb--maybe-create-columns (table ncols target-col)
  "Pad TABLE rows to TARGET-COL columns if allowed.
NCOLS is the current table width.  Checks `org-table-formula-create-columns'
and either silently pads, warns, prompts, or errors.
Always returns the (potentially padded) table."
  (let ((extra (- target-col ncols)))
    (when (> target-col 1000)
      (user-error "Cannot create table wider than 1000 columns"))
    (if (<= extra 0)
        table
      ;; Need to create columns - check policy
      (cond
       ((null org-table-formula-create-columns)
        (user-error "Missing columns in the table.  Aborting"))
       ((eq org-table-formula-create-columns t)
        ;; Silent creation - fall through
        nil)
       ((eq org-table-formula-create-columns 'warn)
        (message "Warning: Out-of-bounds formula added columns"))
       ((eq org-table-formula-create-columns 'prompt)
        (unless (yes-or-no-p "Out-of-bounds formula.  Add columns? ")
          (user-error "Missing columns in the table.  Aborting"))))
      ;; Pad all rows with empty strings
      (mapcar (lambda (row)
                (if (eq row 'hline)
                    'hline
                  (append row (make-list extra ""))))
              table))))

(defun org-table-loeb--preprocess-stored-formulas (eqlist)
  "Preprocess raw formula alist EQLIST from `org-table-get-stored-formulas'.
This function mirrors the LHS/RHS preprocessing that the classic
engine performs in `org-table-recalculate' before evaluating formulas.

Steps:
1. Per-formula expansion: RHS name/first-last substitution, LHS validation.
2. Split into column formulas and field formulas.
3. Expand field formula LHS ranges via `org-table-expand-lhs-ranges'.
4. Resolve named field references to @R$C coordinates.
5. Detect duplicate field formula targets.

Returns the merged (column + field) formula alist with :preprocessed
semantics (RHS already has name substitution and first/last expansion)."
  ;; Detect deprecated &row syntax in each formula
  (dolist (eq eqlist)
    (org-table--error-on-old-row-references (cdr eq)))
  (let (eqlcol eqlfield seen-fields)
    ;; Step 1: Per-formula expansion
    (dolist (eq eqlist)
      (let* ((rhs (org-table-formula-substitute-names
                   (org-table-formula-handle-first/last-rc (cdr eq))))
             (old-lhs (car eq))
             (lhs
              (org-table-formula-handle-first/last-rc
               (cond
                ;; LHS is a hline relative reference - error
                ((string-match "\\`@-?I+" old-lhs)
                 (user-error "Can't assign to hline relative reference"))
                ;; LHS is $< or $> - expand and check for overwrite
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
        ;; Step 2: Split into column vs field formulas
        (if (string-match-p "\\`\\$[0-9]+\\'" lhs)
            (push (cons lhs rhs) eqlcol)
          (push (cons lhs rhs) eqlfield))))
    (setq eqlcol (nreverse eqlcol))

    ;; Step 3: Expand ranges in LHS of field formulas
    (setq eqlfield (org-table-expand-lhs-ranges (nreverse eqlfield)))

    ;; Step 4: Named field resolution
    ;; For field formulas where LHS is a name (not @R$C or $N),
    ;; look up in org-table-named-field-locations and convert to @R$C
    (setq eqlfield
          (mapcar
           (lambda (eq)
             (let ((lhs (car eq))
                   (rhs (cdr eq)))
               (if (string-match-p "\\`[a-zA-Z][_a-zA-Z0-9]*\\'" lhs)
                   ;; Named field: look up location
                   (let ((location (assoc lhs org-table-named-field-locations)))
                     (if location
                         (let* ((line (nth 1 location))
                                (col (nth 2 location))
                                (dline (org-table-line-to-dline line)))
                           (if dline
                               (cons (format "@%d$%d" dline col) rhs)
                             ;; Can't convert - keep name (will error later)
                             eq))
                       ;; Not found in named-field-locations - keep as-is
                       eq))
                 eq)))
           eqlfield))

    ;; Step 5: Duplicate detection for field formulas
    (dolist (eq eqlfield)
      (let* ((name (car eq))
             (reference
              (cond
               ;; Already an @R$C reference
               ((string-match "\\`@\\([0-9]+\\)\\$\\([0-9]+\\)\\'" name)
                name)
               ;; Named field that wasn't resolved (fallback)
               ((string-match-p "\\`[a-zA-Z]" name)
                (let ((loc (assoc name org-table-named-field-locations)))
                  (if loc
                      (format "@%d$%d"
                              (org-table-line-to-dline (nth 1 loc))
                              (nth 2 loc))
                    name)))
               (t name))))
        (when (member reference seen-fields)
          (user-error "Several field/range formulas try to set %s"
                      reference))
        (push reference seen-fields)))

    ;; Return merged list: column formulas first, then field formulas
    (append eqlcol eqlfield)))

(defun org-table-loeb--display-debug-log ()
  "Display collected debug entries in `*Substitution History*' buffer.
Each entry is shown one at a time, prompting the user to continue."
  (when (and (bound-and-true-p org-table-formula-debug)
             org-table-loeb--debug-log)
    (let ((entries (nreverse org-table-loeb--debug-log)))
      (dolist (entry entries)
        (let ((wcf (current-window-configuration))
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
            (let ((result (plist-get entry :result))
                  (fmt (plist-get entry :format))
                  (final (plist-get entry :final)))
              (if (and (stringp result)
                       (string-prefix-p "#ERROR" result))
                  (princ (format "Error:  %s" result))
                (princ (format "Result: %s\nFormat: %s\nFinal:  %s"
                               result (or fmt "NONE") final)))))
          (setq bw (get-buffer-window "*Substitution History*"))
          (org-fit-window-to-buffer bw)
          (unless (let (inhibit-redisplay)
                    (y-or-n-p "Debugging Formula.  Continue to next? "))
            (delete-window bw)
            (set-window-configuration wcf)
            (user-error "Abort"))
          (delete-window bw)
          (message "")
          (set-window-configuration wcf))))))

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
         ;; Compute special rows if not already provided
         (special-rows (or (alist-get :special-rows env)
                           (org-table-loeb--compute-special-rows table)))
         ;; Build complete environment with all needed context
         (env (append
               (list (cons :row-map row-map)
                     (cons :nrows nrows)
                     (cons :ncols ncols)
                     (cons :hline-positions hline-positions)
                     (cons :special-rows special-rows))
               (or env nil)))
         ;; Build dependency graph for cycle detection
         (deps (org-table-loeb--build-deps formulas-alist nrows ncols hline-positions row-map env))
         (cycles (org-table-loeb--detect-cycles deps)))

    ;; Handle cycles: error unless iteration mode allows them
    (cond
     ((and cycles (not org-table-loeb--allow-cycles))
      (user-error "Circular dependency detected in table formulas: %S"
                  (car cycles)))
     ((and cycles org-table-loeb--allow-cycles)
      ;; Collect all cells in SCCs into a hash table for fast lookup
      (let ((cycle-cells (make-hash-table :test 'equal)))
        (dolist (scc cycles)
          (dolist (cell scc)
            (puthash cell t cycle-cells)))
        (setq env (cons (cons :cycle-cells cycle-cells) env)))))

    ;; Build matrix of closures
    (let* ((data-row-idx 0)
           (closure-matrix
            (mapcar
             (lambda (row)
               (if (eq row 'hline)
                   'hline
                 (cl-incf data-row-idx)
                 (let ((col-idx 0))
                   (mapcar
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
         ;; Capture original table text for comparison
         (original-table-text (buffer-substring-no-properties beg end))
         (table (org-table-to-lisp))
         ;; Use org-table-get-stored-formulas to get formulas
         ;; This handles the first TBLFM line only and detects duplicate definitions
         (raw-formulas (org-table-get-stored-formulas))
         ;; Preprocess: expand LHS/RHS, split column/field, expand ranges, etc.
         (formulas (when raw-formulas
                     (org-table-loeb--preprocess-stored-formulas raw-formulas)))
         ;; Compute special rows (rows where first cell matches [_^!$/])
         (special-rows (org-table-loeb--compute-special-rows table))
         ;; Compute recalc marks (nil = all rows, hash = only # and * rows)
         (recalc-rows (org-table-loeb--compute-recalc-rows table))
         ;; Build env with preprocessed flag and special-rows
         (env (list (cons :preprocessed t)
                    (cons :special-rows special-rows)
                    (cons :recalc-rows recalc-rows))))
    (if (null formulas)
        (message "No formulas to calculate")
      ;; Column creation: check if any formula targets a column beyond table width
      (let* ((org-table-loeb--debug-log nil)
             (dims (org-table-loeb--table-dimensions table))
             (ncols (cdr dims))
             (max-target-col (org-table-loeb--max-formula-column formulas))
             (table (if (and max-target-col (> max-target-col ncols))
                        (org-table-loeb--maybe-create-columns
                         table ncols max-target-col)
                      table))
             (result (org-table-loeb-recalculate table formulas env)))
        ;; Render result back to buffer
        (save-excursion
          (goto-char beg)
          (delete-region beg end)
          (org-table-loeb--render-table result))
        ;; Only align if content changed
        (let ((new-end (org-table-end)))
          (unless (or noalign
                      (string= original-table-text
                               (buffer-substring-no-properties beg new-end)))
            (org-table-align)))
        ;; Display debug log after evaluation if debugging is enabled
        (org-table-loeb--display-debug-log)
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

(declare-function org-table--error-on-old-row-references "org-table" (s))
(declare-function org-table-analyze "org-table" ())
(declare-function org-table-get-stored-formulas "org-table" (&optional noerror location))
(declare-function org-table-formula-substitute-names "org-table" (f))
(declare-function org-table-formula-handle-first/last-rc "org-table" (s))
(declare-function org-table-convert-refs-to-rc "org-table" (s))
(declare-function org-table-get-remote-range "org-table" (name-or-id form))
(declare-function org-table-remote-reference-indirection "org-table" (s))
(declare-function org-table-expand-lhs-ranges "org-table" (equations))
(declare-function org-table-line-to-dline "org-table" (line &optional above))
(declare-function org-table-goto-line "org-table" (n))
(declare-function org-table-begin "org-table" ())
(declare-function org-table-end "org-table" ())
(declare-function org-table-to-lisp "org-table" (&optional txt))
(declare-function org-at-table-p "org" (&optional table-type))
(declare-function org-table-align "org-table" ())
(declare-function org-time-stamp-format "org" (&optional with-time inactive custom))
(declare-function org-time-string-to-time "org" (s))

;; org-table-with-shrunk-columns is a macro defined in org-table.el.
;; org-fold-core-ignore-modifications is a macro defined in org-fold-core.el.
;; We need them available at compile time for macro expansion.
(eval-when-compile
  (require 'org-table nil t)
  (require 'org-fold-core nil t))

;; Declare functions used by the macro expansions, to silence
;; byte-compiler warnings about functions that may not be available
;; at compile time but will be at runtime.
(declare-function org-table--list-shrunk-columns "org-table" ())
(declare-function org-table-expand "org-table" (begin end))
(declare-function org-table--shrink-columns "org-table" (columns begin end))
(declare-function org-element-type "org-element" (node &optional anonymous))

(defun org-table-loeb--iterate (&optional arg)
  "Iterate the table until convergence using the loeb engine.
The maximum number of iterations is 10, but a different value can
be chosen with the prefix ARG."
  (let ((imax (if arg (prefix-numeric-value arg) 10))
        (i 0)
        (lasttbl (buffer-substring (org-table-begin) (org-table-end)))
        thistbl)
    (catch 'exit
      (while (< i imax)
        (cl-incf i)
        (let ((org-table-loeb--allow-cycles t))
          (org-table-recalculate-loeb))
        (setq thistbl (buffer-substring (org-table-begin) (org-table-end)))
        (if (not (string= lasttbl thistbl))
            (setq lasttbl thistbl)
          (if (> i 1)
              (message "Convergence after %d iterations" i)
            (message "Table was already stable"))
          (throw 'exit t)))
      (user-error "No convergence after %d iterations" i))))

(defun org-table-loeb--recalculate-advice (orig-fn &optional all noalign)
  "Dispatch to loeb engine when `org-table-formula-engine' is `loeb'.
ORIG-FN is the original `org-table-recalculate' function.
ALL and NOALIGN are passed through as in `org-table-recalculate'.

When `org-table-formula-engine' is `loeb' and ALL is non-nil, this
advice intercepts the call and uses the loeb-based evaluation engine
instead of the classic iterative engine.  When ALL is `iterate' or
\\='(16), the loeb engine iterates the table until convergence."
  (if (and (eq org-table-formula-engine 'loeb) all)
      (progn
        ;; Replicate preamble from org-table-recalculate
        (unless (memq this-command org-recalc-commands)
          (push this-command org-recalc-commands))
        (unless (org-at-table-p)
          (user-error "Not at a table"))
        ;; Analyze table structure (required for org-table metadata)
        (org-table-analyze)
        (if (or (eq all 'iterate) (equal all '(16)))
            ;; Iteration mode
            (org-table-loeb--iterate)
          ;; Normal recalculation with column-width cookie support
          (org-fold-core-ignore-modifications
           (org-table-with-shrunk-columns
            (org-table-recalculate-loeb noalign)))))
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
