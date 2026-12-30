;;; bench-perf.el --- Time and allocation of both engines  -*- lexical-binding: t; -*-

;;; Commentary:

;; Measure whole-table recalculation with the classic and the loeb
;; engine on the same tables: wall-clock seconds, garbage collections
;; and the allocation counters of `memory-use-counts'.
;;
;; Use scripts/bench-perf.sh, which byte-compiles Org and
;; org-table-loeb.el and runs each case in its own Emacs:
;;
;;   scripts/bench-perf.sh /path/to/org-mode results.jsonl
;;   emacs -Q --batch -l scripts/bench-perf.el \
;;     --eval '(bench-perf-report "results.jsonl")'
;;
;; A case is a table as text and a mode.  With mode `all' no formula
;; reads a field which is computed later, so one recalculation of
;; either engine gives the final table.  With mode `forward' some
;; formula does: the script then measures one pass of the classic
;; engine, `org-table-iterate' with the classic engine, and one
;; recalculation with the loeb engine, and compares the tables.
;;
;; Each measurement is repeated on a fresh buffer, after one run which
;; is not counted and a garbage collection.  The time is the whole of
;; `org-table-recalculate': reading the table, computing, storing the
;; fields and aligning.

;;; Code:

(require 'org)
(require 'org-table)
(require 'org-table-loeb)
(require 'cl-lib)
(require 'json)

(org-table-loeb-install)

(defconst bench-perf--counters
  '(conses floats vector_cells symbols string_chars intervals strings)
  "Names of the elements of `memory-use-counts', in order.")

;;;; Tables

(defun bench-perf--rows (n fn)
  "Return N table lines, the Ith built by calling FN with I."
  (mapconcat fn (number-sequence 1 n) "\n"))

(defun bench-perf--abcd (n tblfm &optional footer)
  "Return a table of four columns and N lines with formulas TBLFM.
The first two columns hold numbers.  With FOOTER, add a horizontal
line and an empty line at the end."
  (concat "| a | b | c | d |\n|---+---+---+---|\n"
          (bench-perf--rows
           n (lambda (i) (format "| %d | %d |  |  |" i (* 2 i))))
          (if footer "\n|---+---+---+---|\n|  |  |  |  |" "")
          "\n#+TBLFM: " tblfm))

(defun bench-perf--column-chain (depth n forward)
  "Return a table where DEPTH columns form a chain, on N lines.
Each computed column adds 1 to another one, the last of the chain to
the first column of the table.  With FORWARD non-nil every formula
reads the column which the classic engine computes next, so one
classic pass settles one link only.  Otherwise every formula reads a
column computed before it."
  (let* ((targets (sort (mapcar (lambda (i) (format "$%d" i))
                                (number-sequence 2 (1+ depth)))
                        #'string<))
         (order (if forward targets (reverse targets)))
         (formulas nil))
    (while order
      (push (format "%s=%s+1" (car order) (or (cadr order) "$1")) formulas)
      (setq order (cdr order)))
    (concat "|" (mapconcat (lambda (i) (format " c%d " i))
                           (number-sequence 1 (1+ depth)) "|")
            "|\n|-\n"
            (bench-perf--rows
             n (lambda (i)
                 (concat (format "| %d |" i)
                         (apply #'concat (make-list depth "  |")))))
            "\n#+TBLFM: " (mapconcat #'identity (nreverse formulas) "::"))))

(defun bench-perf--field-chain (depth)
  "Return a one-column table where DEPTH field formulas form a chain.
Every formula reads the field which the classic engine computes next;
the last one reads a number."
  (let ((order (sort (mapcar (lambda (i) (format "@%d$1" i))
                             (number-sequence 1 depth))
                     #'string<))
        (formulas nil))
    (while order
      (push (format "%s=%s+1" (car order)
                    (or (cadr order) (format "@%d$1" (1+ depth))))
            formulas)
      (setq order (cdr order)))
    (concat (bench-perf--rows (1+ depth)
                              (lambda (i) (if (> i depth) "| 1 |" "|  |")))
            "\n#+TBLFM: " (mapconcat #'identity (nreverse formulas) "::"))))

(defun bench-perf--cases ()
  "Return the list of cases, each (ID GROUP NAME MODE TEXT)."
  (let ((cases nil))
    (cl-flet ((add (id group name mode text)
                (push (list id group name mode text) cases)))
      ;; Formulas which read no computed field.
      (dolist (n '(10 100 1000 5000))
        (add (format "col-calc-%d" n) "independent"
             (format "one Calc column formula, %d lines" n) 'all
             (bench-perf--abcd n "$3=$1+$2")))
      (add "col-wide-100" "independent"
           "8 Calc column formulas reading column 1, 100 lines" 'all
           (concat "| a | b | c | d | e | f | g | h | i |\n|-\n"
                   (bench-perf--rows
                    100 (lambda (i) (format "| %d |  |  |  |  |  |  |  |  |" i)))
                   "\n#+TBLFM: "
                   (mapconcat (lambda (k) (format "$%d=$1*%d" k k))
                              (number-sequence 2 9) "::")))
      (dolist (n '(100 1000))
        (add (format "col-lisp-%d" n) "independent"
             (format "one Lisp column formula, %d lines" n) 'all
             (bench-perf--abcd n "$3='(+ $1 $2);N")))
      (add "col-lisp-string-100" "independent"
           "Lisp column formula on strings, 100 lines" 'all
           (bench-perf--abcd 100 "$3='(concat \"$1\" \"-\" \"$2\")"))
      ;; Field and range formulas.
      (add "field-100" "field and range"
           "100 field formulas, one per line" 'all
           (bench-perf--abcd
            100 (mapconcat (lambda (k) (format "@%d$3=@%d$1+@%d$2" k k k))
                           (number-sequence 2 101) "::")))
      (dolist (n '(100 1000))
        (add (format "range-%d" n) "field and range"
             (format "range formula @2$3..@>$3 over %d lines" n) 'all
             (bench-perf--abcd n "@2$3..@>$3=$1+$2")))
      (add "range-2d-100" "field and range"
           "range formula @2$3..@>$4 over 100 lines, 200 fields" 'all
           (bench-perf--abcd 100 "@2$3..@>$4=$1+$2"))
      ;; Formulas reading fields computed before them.
      (dolist (n '(100 1000))
        (add (format "dep2-%d" n) "backward"
             (format "second column reads the first computed one, %d lines" n)
             'all
             (bench-perf--abcd n "$3=$1+$2::$4=$3*2;%.1f"))
        ;; The header of the third column is 0, read by the first line.
        (add (format "running-%d" n) "backward"
             (format "running total reading the line above, %d lines" n) 'all
             (concat "| a | b | 0 | d |\n|---+---+---+---|\n"
                     (bench-perf--rows
                      n (lambda (i) (format "| %d | %d |  |  |" i (* 2 i))))
                     "\n#+TBLFM: $3=@-1$3+$1")))
      (dolist (d '(2 5 10 25 50))
        (add (format "chain-back-%d" d) "backward"
             (format "chain of %d columns, computed in dependency order, 20 lines"
                     d)
             'all (bench-perf--column-chain d 20 nil)))
      ;; Formulas reading fields computed after them.
      (dolist (d '(2 5 10 25 50))
        (add (format "chain-fwd-%d" d) "forward chain"
             (format "chain of %d columns, computed against dependency order, 20 lines"
                     d)
             'forward (bench-perf--column-chain d 20 t)))
      (dolist (n '(200 1000))
        (add (format "chain-fwd-10-%d" n) "forward chain"
             (format "chain of 10 columns against dependency order, %d lines" n)
             'forward (bench-perf--column-chain 10 n t)))
      ;; The column formula is applied before the field formula which
      ;; sets the first value, so one classic pass adds up old values.
      (dolist (n '(100 1000))
        (add (format "running-seed-%d" n) "forward chain"
             (format "running total started by a field formula, %d lines" n)
             'forward
             (bench-perf--abcd n "$3=@-1$3+$1::@2$3=$1")))
      (dolist (d '(2 5 10 25 50 100))
        (add (format "field-chain-%d" d) "forward chain"
             (format "chain of %d field formulas against dependency order" d)
             'forward (bench-perf--field-chain d)))
      ;; Many fields read by one formula.
      (dolist (n '(100 1000))
        (add (format "sum-computed-%d" n) "fan-in"
             (format "sums over %d computed fields" n) 'all
             (bench-perf--abcd
              n (concat "$3=$1+$2::$4=$3*2::@>$3=vsum(@I..@II)"
                        "::@>$4=vsum(@I..@II)")
              t))
        (add (format "share-%d" n) "fan-in"
             (format "range over %d fields in every line" n) 'all
             (bench-perf--abcd n "$3=$1/vsum(@I$1..@>$1);%.4f"))
        (add (format "totals-above-%d" n) "fan-in"
             (format "%d lines read totals computed below them" n) 'forward
             (bench-perf--abcd
              n (concat "$3=$1/@>$1;%.4f::$4=$2/@>$2;%.4f"
                        "::@>$1=vsum(@I..@II)::@>$2=vsum(@I..@II)")
              t)))
      (add "two-level-100" "fan-in"
           "sum of 100 shares of a total computed below them" 'forward
           (bench-perf--abcd
            100 (concat "$3=$1/@>$1;%.4f::@>$1=vsum(@I..@II)"
                        "::@>$3=vsum(@I..@II);%.4f::@>$4=@>$3*100;%.1f")
            t))
      ;; Other features.
      (dolist (n '(100 1000))
        (add (format "remote-%d" n) "remote"
             (format "remote field and remote range in every line, %d lines" n)
             'all
             (concat "#+NAME: rates\n| k | v |\n|---+---|\n"
                     (bench-perf--rows
                      50 (lambda (i) (format "| r%d | %d |" i i)))
                     "\n\n"
                     (bench-perf--abcd
                      n (concat "$3=$1*remote(rates, @2$2)"
                                "::$4=$2+vsum(remote(rates, @I$2..@>$2))")))))
      (add "marked-100" "other"
           "marked table with column and parameter names, 100 lines" 'all
           (concat "| ! | x | y | z |\n|---+---+---+---|\n"
                   "| $ | k=3 |  |  |\n"
                   (bench-perf--rows
                    100 (lambda (i) (format "| # | %d | %d |  |" i (* 2 i))))
                   "\n#+TBLFM: $4=$x*$k+$y"))
      (add "durations-100" "other" "duration formulas, 100 lines" 'all
           (concat "| a | b | c | d |\n|---+---+---+---|\n"
                   (bench-perf--rows
                    100 (lambda (i) (format "| %d:%02d | 0:%02d |  |  |"
                                            (% i 24) (% i 60) (% (* 7 i) 60))))
                   "\n#+TBLFM: $3=$1+$2;T::$4=$1+$2;t")))
    (nreverse cases)))

;;;; Measuring

(defvar bench-perf--passes 0
  "Number of calls of `org-table-recalculate' in the current run.")

(defun bench-perf--count-pass (&rest _)
  "Count one call of `org-table-recalculate'."
  (cl-incf bench-perf--passes))

(defun bench-perf--run (text engine how)
  "Recalculate the last table of TEXT with ENGINE.
HOW is `once' for one recalculation or `iterate' for
`org-table-iterate'.  Return a plist with the seconds, the garbage
collections, the allocation counters, the error if any and the buffer
text."
  (with-temp-buffer
    (org-mode)
    (insert text)
    (goto-char (point-max))
    (re-search-backward "^[ \t]*|")
    (let ((org-table-formula-engine engine)
          (inhibit-message t)
          (message-log-max nil)
          (err nil)
          m0 m1 g0 e0 t0 t1)
      (garbage-collect)
      (setq m0 (memory-use-counts)
            g0 gcs-done
            e0 gc-elapsed
            t0 (float-time))
      (condition-case e
          (if (eq how 'iterate)
              (org-table-iterate 100000)
            (org-table-recalculate 'all))
        (error (setq err (error-message-string e))))
      (setq t1 (float-time)
            m1 (memory-use-counts))
      (list :seconds (- t1 t0)
            :gcs (- gcs-done g0)
            :gc-seconds (- gc-elapsed e0)
            :counts (cl-mapcar #'- m1 m0)
            :error err
            :table (buffer-string)))))

(defun bench-perf--median (numbers)
  "Return the median of NUMBERS."
  (let* ((sorted (sort (copy-sequence numbers) #'<))
         (n (length sorted)))
    (if (cl-oddp n)
        (nth (/ n 2) sorted)
      (/ (+ (nth (1- (/ n 2)) sorted) (nth (/ n 2) sorted)) 2.0))))

(defun bench-perf--measure (text engine how)
  "Measure ENGINE on TEXT, HOW as in `bench-perf--run'.
Return an alist for the results file and the final table."
  (let* ((bench-perf--passes 0)
         (warm (progn
                 (advice-add 'org-table-recalculate :before
                             #'bench-perf--count-pass)
                 (unwind-protect (bench-perf--run text engine how)
                   (advice-remove 'org-table-recalculate
                                  #'bench-perf--count-pass))))
         (passes bench-perf--passes)
         (w (plist-get warm :seconds))
         (runs (cond ((< w 0.05) 15) ((< w 1) 9) ((< w 5) 5) (t 3)))
         (results (cl-loop repeat runs
                           collect (bench-perf--run text engine how)))
         (seconds (mapcar (lambda (r) (plist-get r :seconds)) results)))
    (cons
     `((runs . ,runs)
       (passes . ,passes)
       (seconds . ,(bench-perf--median seconds))
       (seconds_min . ,(apply #'min seconds))
       (seconds_max . ,(apply #'max seconds))
       (gcs . ,(bench-perf--median
                (mapcar (lambda (r) (plist-get r :gcs)) results)))
       (gc_seconds . ,(bench-perf--median
                       (mapcar (lambda (r) (plist-get r :gc-seconds))
                               results)))
       ,@(cl-loop for name in bench-perf--counters
                  for i from 0
                  collect
                  (cons name
                        (bench-perf--median
                         (mapcar (lambda (r) (nth i (plist-get r :counts)))
                                 results))))
       (error . ,(plist-get warm :error)))
     (plist-get (car results) :table))))

(defun bench-perf-list ()
  "Print the identifiers of the cases, one per line."
  (dolist (case (bench-perf--cases))
    (princ (car case))
    (terpri)))

(defun bench-perf-case (id)
  "Measure the case named ID and print one line of JSON."
  (pcase-let* ((`(,_ ,group ,name ,mode ,text)
                (or (assoc id (bench-perf--cases))
                    (error "No such case: %s" id)))
               (load0 (car (load-average t)))
               (classic (bench-perf--measure text 'classic 'once))
               (iterate (and (eq mode 'forward)
                             (bench-perf--measure text 'classic 'iterate)))
               (loeb (bench-perf--measure text 'loeb 'once))
               ;; A second loeb recalculation, on the result of the first.
               (again (plist-get
                       (bench-perf--run (cdr loeb) 'loeb 'once) :table))
               (final (cdr (or iterate classic))))
    (princ
     (json-encode
      `((id . ,id) (group . ,group) (name . ,name)
        (mode . ,(symbol-name mode))
        (load_before . ,load0)
        (load_after . ,(car (load-average t)))
        (classic_once . ,(car classic))
        (classic_iterate . ,(car iterate))
        (loeb_once . ,(car loeb))
        (single_pass_final . ,(if (equal (cdr classic) final) t :json-false))
        (loeb_equals_final . ,(if (equal (cdr loeb) final) t :json-false))
        (loeb_stable . ,(if (equal (cdr loeb) again) t :json-false)))))
    (terpri)))

;;;; Report

(defun bench-perf--read (file)
  "Return the results in FILE, one alist per line of JSON."
  (with-temp-buffer
    (insert-file-contents file)
    (let ((json-object-type 'alist) (json-array-type 'list)
          (json-false nil) (json-null nil)
          (results nil))
      (while (not (eobp))
        (unless (looking-at-p "[ \t]*$")
          (push (json-read-from-string
                 (buffer-substring (point) (line-end-position)))
                results))
        (forward-line 1))
      (nreverse results))))

(defun bench-perf--ratio (classic loeb)
  "Format how CLASSIC compares to LOEB, both numbers."
  (cond ((and (zerop classic) (zerop loeb)) "-")
        ((zerop loeb) "inf")
        (t (format "%.2fx" (/ (float classic) loeb)))))

(defun bench-perf--seconds (m)
  "Format the seconds of measurement M with their spread."
  (format "%.4f (%.4f-%.4f)"
          (alist-get 'seconds m) (alist-get 'seconds_min m)
          (alist-get 'seconds_max m)))

(defun bench-perf-report (file)
  "Print Markdown tables for the results in FILE."
  (let ((results (bench-perf--read file)))
    (princ "### Seconds\n\n")
    (princ "Median of the runs, with the fastest and the slowest run.\n")
    (princ "\"To final\" is `org-table-iterate` when one classic pass does\n")
    (princ "not give the final table, one pass otherwise.  The ratio is\n")
    (princ "classic to final divided by loeb: above 1 loeb is faster.\n\n")
    (princ "| Case | Classic, one pass | Final? | Classic, iterate | Passes | Loeb, once | Ratio | Same table |\n")
    (princ "|------|------------------:|:------:|-----------------:|-------:|-----------:|------:|:----------:|\n")
    (dolist (r results)
      (if (alist-get 'timeout r)
          (princ (format "| `%s` | killed after the time limit | | | | | | |\n"
                         (alist-get 'id r)))
        (let* ((once (alist-get 'classic_once r))
               (iter (alist-get 'classic_iterate r))
               (loeb (alist-get 'loeb_once r))
               (final (or iter once)))
          (princ (format "| `%s` %s | %s | %s | %s | %s | %s | %s | %s |\n"
                         (alist-get 'id r) (alist-get 'name r)
                         (bench-perf--seconds once)
                         (if (alist-get 'single_pass_final r) "yes" "no")
                         (if iter (bench-perf--seconds iter) "-")
                         (if iter (alist-get 'passes iter) 1)
                         (bench-perf--seconds loeb)
                         (bench-perf--ratio (alist-get 'seconds final)
                                            (alist-get 'seconds loeb))
                         (cond ((not (alist-get 'loeb_equals_final r)) "NO")
                               ((not (alist-get 'loeb_stable r)) "unstable")
                               (t "yes")))))))
    (princ "\n### Cons cells and garbage collection\n\n")
    (princ "Classic is the measurement which reaches the final table.\n\n")
    (princ "| Case | Classic conses | Loeb conses | Ratio | Classic GCs | Loeb GCs | Classic GC s | Loeb GC s |\n")
    (princ "|------|---------------:|------------:|------:|------------:|---------:|-------------:|----------:|\n")
    (dolist (r results)
      (unless (alist-get 'timeout r)
        (let* ((final (or (alist-get 'classic_iterate r)
                          (alist-get 'classic_once r)))
               (loeb (alist-get 'loeb_once r)))
          (princ (format "| `%s` | %d | %d | %s | %s | %s | %.4f | %.4f |\n"
                         (alist-get 'id r)
                         (alist-get 'conses final) (alist-get 'conses loeb)
                         (bench-perf--ratio (alist-get 'conses final)
                                            (alist-get 'conses loeb))
                         (alist-get 'gcs final) (alist-get 'gcs loeb)
                         (alist-get 'gc_seconds final)
                         (alist-get 'gc_seconds loeb))))))
    (princ "\n### All allocation counters\n\n")
    (princ "Elements of `memory-use-counts`, allocated during the measurement.\n")
    (princ "C1 is one classic pass, CI is classic `org-table-iterate`, L is loeb.\n\n")
    (princ "| Case | | Conses | Floats | Vector cells | Symbols | String chars | Intervals | Strings |\n")
    (princ "|------|--|-------:|-------:|-------------:|--------:|-------------:|----------:|--------:|\n")
    (dolist (r results)
      (unless (alist-get 'timeout r)
        (pcase-dolist (`(,label . ,key) '(("C1" . classic_once)
                                          ("CI" . classic_iterate)
                                          ("L" . loeb_once)))
          (let ((m (alist-get key r)))
            (when m
              (princ (format "| `%s` | %s | %s |\n" (alist-get 'id r) label
                             (mapconcat
                              (lambda (c) (format "%d" (alist-get c m)))
                              bench-perf--counters " | "))))))))))

;;; bench-perf.el ends here
