;;; compare-loeb.el --- classic vs loeb differential runner -*- lexical-binding: t; -*-

;;; Commentary:

;; Differential harness contributed by Ihor Radchenko (emacs-orgmode,
;; 2026-08-23).  Each case is recalculated with the classic engine and
;; with the loeb engine, and the resulting tables are compared with
;; `org-table-to-lisp'.
;;
;; Run:
;;
;;   emacs -Q --batch \
;;     -L /path/to/org-mode/lisp -L /path/to/org-mode/testing \
;;     -L /path/to/org-table-loeb \
;;     -l scripts/compare-loeb.el
;;
;; The process exits with status 1 when any case diverges.

;;; Code:

(require 'org)
(require 'org-table)
(require 'org-table-loeb)
(org-table-loeb-install)

(defvar cmp--diverged 0
  "Number of cases whose engines disagreed.")

(defun cmp--result (text engine all)
  "Run TEXT through ENGINE with ALL recalc arg; return stripped table as list."
  (let ((buf (generate-new-buffer " *cmp*")))
    (unwind-protect
        (with-current-buffer buf
          (org-mode)
          (insert text)
          (goto-char (point-min))
          (let ((org-table-formula-engine engine))
            (condition-case err
                (org-table-recalculate all)
              (error (format "ERROR<%s>" (error-message-string err)))))
          (mapcar (lambda (row)
                    (if (eq row 'hline) 'hline
                      (mapcar (lambda (c) (if (stringp c) (substring-no-properties c) c))
                              row)))
                  (org-table-to-lisp)))
      (kill-buffer buf))))

(defun cmp--case (label text &optional all)
  "Compare both engines on TEXT, reporting under LABEL.
ALL is the argument passed to `org-table-recalculate'."
  (let* ((all (or all 'all))
         (c (cmp--result text 'classic all))
         (l (cmp--result text 'loeb all)))
    (princ (format "%-28s %s\n" label (if (equal c l) "MATCH" "DIVERGE")))
    (unless (equal c l)
      (setq cmp--diverged (1+ cmp--diverged))
      (princ (format "   classic=%S\n   loeb   =%S\n" c l)))))

(cmp--case "iter-convergent" "| 100 |    |
#+TBLFM: @1$2=floor(($1+@1$2)/2)" 'iterate)

(cmp--case "iter-divergent" "| 0 |   |
#+TBLFM: @1$1=1+@1$1" 'iterate)

(cmp--case "f-neg-1" "| 5 |   |
#+TBLFM: @1$2=@1$1/4;f-1")

(cmp--case "f-neg-2" "| 5 |   |
#+TBLFM: @1$2=@1$1/2;f-2")

(cmp--case "bare-row-range" "| 10 |
| 20 |
| 30 |
|    |
#+TBLFM: @>$1=vsum(@2..@-1)")

(cmp--case "end-col-omitted" "| 1 | 2 | 3 |
| 4 | 5 | 6 |
| 0 | 0 |   |
#+TBLFM: @3$3=vsum(@1$1..@3)")

(cmp--case "rel-range-end-col" "| 1 | 2 | 3 |
| 4 | 5 | 6 |
| 0 | 0 |   |
#+TBLFM: @3$3=vsum(@-1$-2..@-1)")

(cmp--case "self-ref-dollar-gt" "| 1 | 2 | 3 | 4 | 5 |   |
#+TBLFM: $6=$>+$>>")

(cmp--case "L-flag-substring" "| hello world | 0 | 5 |   |
#+TBLFM: @1$4='(substring \"$1\" $2 $3);L")

(cmp--case "E-nan-if" "| 1 |   |   |
#+TBLFM: @1$3=if(\"$1\" == \"nan\" || \"$2\" == \"nan\", string(\"\"), $1 + $2); E f-1")

(when noninteractive
  (kill-emacs (if (zerop cmp--diverged) 0 1)))

;;; compare-loeb.el ends here
