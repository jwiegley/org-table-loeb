;;; bench-perf.el --- Time and allocation of both engines  -*- lexical-binding: t; -*-

;;; Commentary:

;; Measure whole-table recalculation with the classic and the loeb
;; engine on the same tables: wall-clock seconds, garbage collections
;; and the allocation counters of `memory-use-counts'.
;;
;; Use scripts/bench-perf.sh, which byte-compiles Org and
;; org-table-loeb.el and runs each case in its own Emacs:
;;
;;   scripts/bench-perf.sh /path/to/org-mode run1.jsonl
;;   emacs -Q --batch -l scripts/bench-perf.el \
;;     --eval '(bench-perf-report "run1.jsonl" "run2.jsonl")'
;;
;; A case is a table as text and a mode.  With mode `all' no formula
;; reads a field which is computed later, so one recalculation of
;; either engine gives the final table.  With mode `forward' some
;; formula does: the script then measures one pass of the classic
;; engine, `org-table-iterate' with the classic engine, and one
;; recalculation with the loeb engine, and compares the tables.
;;
;; Every run is on a fresh buffer, after a garbage collection, and
;; covers the whole of `org-table-recalculate': reading the table,
;; computing, storing the fields and aligning.  A timed sample is one
;; run, or the mean of as many runs as last
;; `bench-perf-sample-seconds' together.  The measurements of a
;; case take turns, classic then loeb, so that a slow moment of the
;; machine does not fall on one engine only.  When the timings of one
;; measurement are spread by more than `bench-perf-max-spread' the
;; machine was disturbed: the runs of the case are thrown away and
;; repeated.
;;
;; `bench-perf-report' pools the runs of several result files;
;; `bench-perf-confirm' compares one more file with them.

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

(defconst bench-perf--kinds
  '((classic_once classic once)
    (classic_iterate classic iterate)
    (loeb_once loeb once))
  "The measurements, each (KEY ENGINE HOW).
HOW is `once' for one recalculation or `iterate' for
`org-table-iterate'.")

(defvar bench-perf-max-spread 0.15
  "Largest accepted spread of the timings of one measurement.
The spread is the slowest run minus the fastest, divided by the
median.  Above it the runs of the case are repeated.")

(defvar bench-perf-attempts 6
  "How many times the runs of a case are made at most.")

(defvar bench-perf--passes 0
  "Number of calls of `org-table-recalculate' in the current run.")

(defun bench-perf--count-pass (&rest _)
  "Count one call of `org-table-recalculate'."
  (cl-incf bench-perf--passes))

(defun bench-perf--run (text engine how)
  "Recalculate the last table of TEXT with ENGINE.
HOW is `once' or `iterate'.  Return a plist with the seconds, the
garbage collections, the allocation counters, the error if any and
the buffer text."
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

(defun bench-perf--spread (numbers)
  "Return the spread of NUMBERS relative to their median."
  (/ (- (apply #'max numbers) (apply #'min numbers))
     (bench-perf--median numbers)))

(defun bench-perf--warm (text engine how)
  "Make two runs which are not timed, as `bench-perf--run'.
TEXT, ENGINE and HOW are passed to it.  Return (SECONDS PASSES ERROR)
of the second one."
  (let ((bench-perf--passes 0)
        result)
    ;; The first run loads Calc and fills caches; it is not the one
    ;; whose time decides how many runs make a sample.
    (bench-perf--run text engine how)
    (setq bench-perf--passes 0)
    (advice-add 'org-table-recalculate :before #'bench-perf--count-pass)
    (unwind-protect
        (setq result (bench-perf--run text engine how))
      (advice-remove 'org-table-recalculate #'bench-perf--count-pass))
    (list (plist-get result :seconds) bench-perf--passes
          (plist-get result :error))))

(defvar bench-perf-sample-seconds 0.02
  "Shortest time which one timed sample lasts.
A recalculation shorter than this is repeated, each time on a fresh
buffer, and the sample is the mean: the timings of a recalculation of
a millisecond are spread by the clock and the scheduler alone.")

(defun bench-perf--sample (text engine how batch)
  "Return the result of `bench-perf--run' with the mean of BATCH runs.
TEXT, ENGINE and HOW are passed to it.  The seconds are the mean, the
other values are those of the last run."
  (let ((total 0.0)
        result)
    (dotimes (_ batch)
      (setq result (bench-perf--run text engine how))
      (setq total (+ total (plist-get result :seconds))))
    (plist-put result :seconds (/ total batch))))

(defun bench-perf--timed (text kinds runs batches)
  "Run the measurements KINDS on TEXT in turn, RUNS times.
BATCHES is an alist from the key of a kind to the number of runs in
one of its samples.  Return an alist from the key of each kind to its
results in order."
  (let ((acc (mapcar (lambda (kind) (list (car kind))) kinds)))
    (dotimes (_ runs)
      (dolist (kind kinds)
        (let ((cell (assq (car kind) acc)))
          (setcdr cell (cons (bench-perf--sample
                              text (nth 1 kind) (nth 2 kind)
                              (cdr (assq (car kind) batches)))
                             (cdr cell))))))
    (dolist (cell acc)
      (setcdr cell (nreverse (cdr cell))))
    acc))

(defun bench-perf--worst-spread (timed)
  "Return the largest spread of the seconds in TIMED.
TIMED is a value of `bench-perf--timed'."
  (apply #'max
         (mapcar (lambda (cell)
                   (bench-perf--spread
                    (mapcar (lambda (r) (plist-get r :seconds)) (cdr cell))))
                 timed)))

(defun bench-perf--summary (results warm batch)
  "Return the alist of one measurement for the results file.
RESULTS are its timed samples of BATCH runs each, WARM is the value
of `bench-perf--warm'."
  (let ((seconds (mapcar (lambda (r) (plist-get r :seconds)) results)))
    `((passes . ,(nth 1 warm))
      (batch . ,batch)
      (seconds . ,(bench-perf--median seconds))
      (seconds_min . ,(apply #'min seconds))
      (seconds_max . ,(apply #'max seconds))
      (seconds_all . ,(vconcat seconds))
      (gcs . ,(bench-perf--median
               (mapcar (lambda (r) (plist-get r :gcs)) results)))
      (gc_seconds . ,(bench-perf--median
                      (mapcar (lambda (r) (plist-get r :gc-seconds)) results)))
      ,@(cl-loop for name in bench-perf--counters
                 for i from 0
                 collect
                 (cons name
                       (bench-perf--median
                        (mapcar (lambda (r) (nth i (plist-get r :counts)))
                                results))))
      (error . ,(nth 2 warm)))))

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
               (kinds (if (eq mode 'forward)
                          bench-perf--kinds
                        (cl-remove 'classic_iterate bench-perf--kinds
                                   :key #'car)))
               (load0 (car (load-average t)))
               (warm (mapcar (lambda (kind)
                               (cons (car kind)
                                     (bench-perf--warm text (nth 1 kind)
                                                       (nth 2 kind))))
                             kinds))
               (batches
                (mapcar (lambda (w)
                          (cons (car w)
                                (max 1 (min 500
                                            (ceiling bench-perf-sample-seconds
                                                     (max (cadr w) 1e-5))))))
                        warm))
               (total (apply #'+ (mapcar (lambda (w)
                                           (* (cadr w)
                                              (cdr (assq (car w) batches))))
                                         warm)))
               (runs (cond ((< total 0.2) 25) ((< total 2) 11)
                           ((< total 10) 7) (t 5)))
               (attempts 0)
               (timed nil)
               (spread nil))
    ;; Repeat while the machine was disturbed; keep the calmest runs.
    (while (and (< attempts bench-perf-attempts)
                (or (null spread) (> spread bench-perf-max-spread)))
      (cl-incf attempts)
      (let* ((new (bench-perf--timed text kinds runs batches))
             (s (bench-perf--worst-spread new)))
        (when (or (null spread) (< s spread))
          (setq timed new
                spread s))))
    (let* ((table (lambda (key)
                    (plist-get (cadr (assq key timed)) :table)))
           (final (funcall table (if (eq mode 'forward)
                                     'classic_iterate
                                   'classic_once)))
           (loeb (funcall table 'loeb_once))
           ;; A second loeb recalculation, on the result of the first.
           (again (plist-get (bench-perf--run loeb 'loeb 'once) :table)))
      (princ
       (json-encode
        `((id . ,id) (group . ,group) (name . ,name)
          (mode . ,(symbol-name mode))
          (load_before . ,load0)
          (load_after . ,(car (load-average t)))
          (runs . ,runs)
          (attempts . ,attempts)
          (spread . ,spread)
          (disturbed . ,(if (> spread bench-perf-max-spread) t :json-false))
          ,@(mapcar (lambda (kind)
                      (let ((key (car kind)))
                        (cons key
                              (and (assq key timed)
                                   (bench-perf--summary
                                    (cdr (assq key timed))
                                    (cdr (assq key warm))
                                    (cdr (assq key batches)))))))
                    bench-perf--kinds)
          (single_pass_final
           . ,(if (equal (funcall table 'classic_once) final) t :json-false))
          (loeb_equals_final . ,(if (equal loeb final) t :json-false))
          (loeb_stable . ,(if (equal loeb again) t :json-false)))))
      (terpri))))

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

(defun bench-perf--pool (files)
  "Return the results in FILES grouped by case.
Each element is the list of the results of one case, one per file, in
the order of the cases in the first file."
  (let ((all (mapcar #'bench-perf--read files)))
    (mapcar (lambda (first)
              (delq nil
                    (mapcar (lambda (results)
                              (cl-find (alist-get 'id first) results
                                       :key (lambda (r) (alist-get 'id r))
                                       :test #'equal))
                            all)))
            (car all))))

(defun bench-perf--final (result)
  "Return the key of the classic measurement of RESULT reaching the end."
  (if (alist-get 'classic_iterate result) 'classic_iterate 'classic_once))

(defun bench-perf--pooled (rs key)
  "Return the seconds of every run of measurement KEY in the results RS."
  (apply #'append
         (mapcar (lambda (r) (alist-get 'seconds_all (alist-get key r))) rs)))

(defun bench-perf--paired (rs)
  "Return loeb seconds divided by classic seconds for every turn in RS.
Classic is the measurement which reaches the final table."
  (apply #'append
         (mapcar (lambda (r)
                   (cl-mapcar #'/
                              (alist-get 'seconds_all (alist-get 'loeb_once r))
                              (alist-get 'seconds_all
                                         (alist-get (bench-perf--final r) r))))
                 rs)))

(defun bench-perf--time-ratio (rs)
  "Return loeb seconds divided by classic seconds, medians of RS."
  (/ (bench-perf--median (bench-perf--pooled rs 'loeb_once))
     (bench-perf--median
      (bench-perf--pooled rs (bench-perf--final (car rs))))))

(defun bench-perf--count-ratio (r counter)
  "Return COUNTER of loeb divided by COUNTER of classic in result R."
  (let ((classic (alist-get counter (alist-get (bench-perf--final r) r)))
        (loeb (alist-get counter (alist-get 'loeb_once r))))
    (if (zerop classic) 1.0 (/ (float loeb) classic))))

(defun bench-perf--seconds (rs key)
  "Format the seconds of measurement KEY pooled from the results RS."
  (let ((all (bench-perf--pooled rs key)))
    (format "%.4f (%.4f-%.4f)" (bench-perf--median all)
            (apply #'min all) (apply #'max all))))

(defun bench-perf--pooled-value (rs key field)
  "Return the median over the results RS of FIELD of measurement KEY."
  (bench-perf--median
   (mapcar (lambda (r) (alist-get field (alist-get key r))) rs)))

(defun bench-perf--same-counts (rs)
  "Return non-nil when the allocation counters agree in the results RS."
  (cl-every
   (lambda (r)
     (cl-every
      (lambda (kind)
        (let ((a (alist-get (car kind) (car rs)))
              (b (alist-get (car kind) r)))
          (cl-every (lambda (c) (equal (alist-get c a) (alist-get c b)))
                    (cons 'gcs bench-perf--counters))))
      bench-perf--kinds))
   (cdr rs)))

(defun bench-perf--range (numbers)
  "Format the smallest and the largest of NUMBERS."
  (let ((lo (apply #'min numbers)) (hi (apply #'max numbers)))
    (if (= lo hi) (format "%.3g" lo) (format "%.3g to %.3g" lo hi))))

(defun bench-perf-report (&rest files)
  "Print Markdown tables for the results pooled from FILES."
  (let* ((pool (bench-perf--pool files))
         (killed (cl-remove-if-not
                  (lambda (rs)
                    (cl-some (lambda (r) (alist-get 'timeout r)) rs))
                  pool))
         (pool (cl-set-difference pool killed))
         (all (apply #'append pool)))
    (princ (format "%d result files, %d cases.  One-minute load average at the start of a case: %.2f to %.2f.  "
                   (length files) (length pool)
                   (apply #'min (mapcar (lambda (r) (alist-get 'load_before r))
                                        all))
                   (apply #'max (mapcar (lambda (r) (alist-get 'load_before r))
                                        all))))
    (princ (format "Cases whose runs were repeated because of the spread: %d of %d; still above the limit after the last attempt: %d.  "
                   (cl-count-if (lambda (r) (> (alist-get 'attempts r) 1)) all)
                   (length all)
                   (cl-count-if (lambda (r) (alist-get 'disturbed r)) all)))
    (princ (format "Cases whose allocation counters differ between the files: %d.\n"
                   (cl-count-if-not #'bench-perf--same-counts pool)))
    (dolist (rs killed)
      (princ (format "\nKilled after the time limit: `%s`.\n"
                     (alist-get 'id (car rs)))))
    (princ "\n### By workload\n\n")
    (princ "Ratios are loeb divided by classic: below 1 loeb needs less.\n\n")
    (princ "| Workload | Cases | Classic passes | Seconds, loeb / classic | Cons cells, loeb / classic | Loeb slower in | Loeb more cons cells in |\n")
    (princ "|----------|------:|---------------:|------------------------:|---------------------------:|---------------:|------------------------:|\n")
    (let ((groups nil))
      (dolist (rs pool)
        (let* ((r (car rs))
               (key (cons (alist-get 'group r) (alist-get 'mode r)))
               (cell (or (assoc key groups)
                         (car (push (list key) groups)))))
          (setcdr cell (cons rs (cdr cell)))))
      (dolist (cell (reverse groups))
        (let* ((members (cdr cell))
               (times (mapcar #'bench-perf--time-ratio members))
               (conses (mapcar (lambda (rs)
                                 (bench-perf--count-ratio (car rs) 'conses))
                               members)))
          (princ (format "| %s%s | %d | %s | %s | %s | %d | %d |\n"
                         (caar cell)
                         (if (equal (cdar cell) "forward")
                             ", classic has to iterate" "")
                         (length members)
                         (bench-perf--range
                          (mapcar (lambda (rs)
                                    (alist-get
                                     'passes
                                     (alist-get (bench-perf--final (car rs))
                                                (car rs))))
                                  members))
                         (bench-perf--range times)
                         (bench-perf--range conses)
                         (cl-count-if (lambda (x) (> x 1)) times)
                         (cl-count-if (lambda (x) (> x 1)) conses))))))
    (princ "\n### Seconds\n\n")
    (princ "Median of all runs, with the fastest and the slowest run.  The\n")
    (princ "ratio is loeb divided by the classic measurement which reaches the\n")
    (princ "final table (`org-table-iterate` when one pass does not): below 1\n")
    (princ "loeb is faster.  Its range is that of the ratio taken turn by turn.\n\n")
    (princ "| Case | Classic, one pass | Final? | Classic, iterate | Passes | Loeb, once | Loeb / classic | Same table |\n")
    (princ "|------|------------------:|:------:|-----------------:|-------:|-----------:|---------------:|:----------:|\n")
    (dolist (rs pool)
      (let* ((r (car rs))
             (iter (alist-get 'classic_iterate r))
             (paired (bench-perf--paired rs)))
        (princ (format "| `%s` %s | %s | %s | %s | %s | %s | %.3g (%.3g-%.3g) | %s |\n"
                       (alist-get 'id r) (alist-get 'name r)
                       (bench-perf--seconds rs 'classic_once)
                       (if (cl-every (lambda (x) (alist-get 'single_pass_final x))
                                     rs)
                           "yes" "no")
                       (if iter (bench-perf--seconds rs 'classic_iterate) "-")
                       (if iter (alist-get 'passes iter) 1)
                       (bench-perf--seconds rs 'loeb_once)
                       (bench-perf--time-ratio rs)
                       (apply #'min paired) (apply #'max paired)
                       (cond ((not (cl-every
                                    (lambda (x) (alist-get 'loeb_equals_final x))
                                    rs))
                              "NO")
                             ((not (cl-every
                                    (lambda (x) (alist-get 'loeb_stable x)) rs))
                              "unstable")
                             (t "yes"))))))
    (princ "\n### Cons cells and garbage collection\n\n")
    (princ "Classic is the measurement which reaches the final table.  The\n")
    (princ "ratio is loeb divided by classic: below 1 loeb allocates less.\n")
    (princ "Collections and their seconds are medians over the result files.\n\n")
    (princ "| Case | Classic conses | Loeb conses | Loeb / classic | Classic GCs | Loeb GCs | Classic GC s | Loeb GC s |\n")
    (princ "|------|---------------:|------------:|---------------:|------------:|---------:|-------------:|----------:|\n")
    (dolist (rs pool)
      (let ((r (car rs)))
        (princ (format "| `%s` | %d | %d | %.3g | %s | %s | %.4f | %.4f |\n"
                       (alist-get 'id r)
                       (bench-perf--pooled-value
                        rs (bench-perf--final r) 'conses)
                       (bench-perf--pooled-value rs 'loeb_once 'conses)
                       (bench-perf--count-ratio r 'conses)
                       (bench-perf--pooled-value
                        rs (bench-perf--final r) 'gcs)
                       (bench-perf--pooled-value rs 'loeb_once 'gcs)
                       (bench-perf--pooled-value
                        rs (bench-perf--final r) 'gc_seconds)
                       (bench-perf--pooled-value rs 'loeb_once 'gc_seconds)))))
    (princ "\n### All allocation counters\n\n")
    (princ "Elements of `memory-use-counts` allocated during one run, with\n")
    (princ "the garbage collections and their seconds; medians over the\n")
    (princ "result files.  C1 is one classic pass, CI is classic\n")
    (princ "`org-table-iterate`, L is loeb.\n\n")
    (princ "| Case | | Conses | Floats | Vector cells | Symbols | String chars | Intervals | Strings | GCs | GC s |\n")
    (princ "|------|--|-------:|-------:|-------------:|--------:|-------------:|----------:|--------:|----:|-----:|\n")
    (dolist (rs pool)
      (pcase-dolist (`(,label . ,key) '(("C1" . classic_once)
                                        ("CI" . classic_iterate)
                                        ("L" . loeb_once)))
        (when (alist-get key (car rs))
          (princ (format "| `%s` | %s | %s | %s | %.4f |\n"
                         (alist-get 'id (car rs)) label
                         (mapconcat
                          (lambda (c)
                            (format "%d" (bench-perf--pooled-value rs key c)))
                          bench-perf--counters " | ")
                         (bench-perf--pooled-value rs key 'gcs)
                         (bench-perf--pooled-value rs key 'gc_seconds))))))))

(defun bench-perf-confirm (confirm &rest files)
  "Compare the results in the file CONFIRM with those pooled from FILES.
Print one line per case which disagrees, and a summary."
  (let ((pool (bench-perf--pool files))
        (new (bench-perf--read confirm))
        (cases 0) (direction 0) (within 0) (counts 0) (tables 0))
    (princ "| Case | Reported loeb / classic | Confirming run | Same direction | Within range | Same counters |\n")
    (princ "|------|------------------------:|---------------:|:--------------:|:------------:|:-------------:|\n")
    (dolist (rs pool)
      (let* ((id (alist-get 'id (car rs)))
             (r (cl-find id new :key (lambda (x) (alist-get 'id x))
                         :test #'equal))
             (paired (bench-perf--paired rs))
             (lo (apply #'min paired))
             (hi (apply #'max paired))
             (reported (bench-perf--time-ratio rs))
             (seen (and r (not (alist-get 'timeout r))
                        (bench-perf--time-ratio (list r))))
             (same-direction (and seen (eq (< reported 1) (< seen 1))))
             (inside (and seen (<= lo seen hi)))
             (same-counts (and seen (bench-perf--same-counts (list (car rs) r))))
             (same-table (and seen (alist-get 'loeb_equals_final r)
                              (alist-get 'loeb_stable r))))
        (cl-incf cases)
        (when same-direction (cl-incf direction))
        (when inside (cl-incf within))
        (when same-counts (cl-incf counts))
        (when same-table (cl-incf tables))
        (princ (format "| `%s` | %.3g (%.3g-%.3g) | %s | %s | %s | %s |\n"
                       id reported lo hi
                       (if seen (format "%.3g" seen) "missing")
                       (if same-direction "yes" "NO")
                       (if inside "yes" "NO")
                       (if same-counts "yes" "NO")))))
    (princ (format "\n%d cases: same direction %d, within the reported range %d, same allocation counters %d, loeb table equal to the classic final table and stable %d.\n"
                   cases direction within counts tables))))

;;; bench-perf.el ends here
