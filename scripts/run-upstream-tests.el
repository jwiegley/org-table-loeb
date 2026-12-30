;;; run-upstream-tests.el --- Org's table tests under the loeb engine  -*- lexical-binding: t; -*-

;;; Commentary:

;; Run testing/lisp/test-org-table.el from the Org source tree with
;; the loeb engine installed and selected, so that every whole-table
;; recalculation in Org's own test suite goes through it.
;;
;;   emacs -Q --batch \
;;     -L /path/to/org-mode/lisp -L /path/to/org-mode/testing \
;;     -L /path/to/org-mode/testing/lisp -L /path/to/org-table-loeb \
;;     -l scripts/run-upstream-tests.el
;;
;; Set the environment variable LOEB_ENGINE to "classic" to run the
;; same tests with the classic engine, as a baseline.  The number of
;; recalculations which went through the loeb engine is printed, to
;; show that the engine was exercised.

;;; Code:

(require 'org)
(require 'org-test)
(require 'org-table-loeb)
(require 'ert)

(defvar run-upstream-tests--count 0
  "Number of table recalculations done by the loeb engine.")

(org-table-loeb-install)
(setq-default org-table-formula-engine
              (if (equal (getenv "LOEB_ENGINE") "classic") 'classic 'loeb))
;; Upstream expectations are those of one pass of the classic engine.
(setq org-table-loeb-resolve-forward-references
      (equal (getenv "LOEB_FORWARD") "t"))

(advice-add 'org-table-loeb--recalculate-table :before
            (lambda (&rest _) (setq run-upstream-tests--count
                                    (1+ run-upstream-tests--count))))

(load "test-org-table" nil t)

(add-hook 'kill-emacs-hook
          (lambda ()
            (princ (format "\nEngine: %s; recalculations by the loeb engine: %d\n"
                           org-table-formula-engine
                           run-upstream-tests--count))))

(ert-run-tests-batch-and-exit "^test-org-table/")

;;; run-upstream-tests.el ends here
