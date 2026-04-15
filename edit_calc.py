#!/usr/bin/env python3
import re

# Read the file
with open('org-table-loeb.el', 'r') as f:
    content = f.read()

# Find and replace the specific section
old_pattern = r'''                    ;; Evaluate Lisp expressions in the formula using lexical binding
                    \(while \(re-search-forward "\(org-table-loeb--\\\\\(get\\\\\|expand-\[a-z\]\+-range\\\\\)\[^\)\]\+\)" nil t\)
                      \(let\* \(\(expr \(match-string 0\)\)
                             ;; Use cl-progv to establish lexical bindings
                             \(value \(cl-progv '\(the-matrix the-row-map\)
                                        \(list the-matrix the-row-map\)
                                      \(eval \(read expr\) t\)\)\)\)
                        ;; Handle empty values according to format flags
                        \(setq value \(org-table-loeb--handle-empty-value value format-flags\)\)
                        ;; Convert time values to seconds when time flags are set
                        \(when has-time-flags
                          \(setq value \(org-table-loeb--time-to-seconds value\)\)\)
                        ;; N flag: coerce non-numeric values to 0 for Calc
                        \(when force-numbers
                          \(setq value \(number-to-string \(string-to-number value\)\)\)\)
                        \(replace-match \(format "%s" value\) t t\)\)\)'''

new_text = '''                    ;; Evaluate Lisp expressions in the formula using lexical binding
                    (while (re-search-forward "(org-table-loeb--\\\\(get\\\\|expand-[a-z]+-range\\\\)[^)]+)" nil t)
                      (let* ((expr (match-string 0))
                             (fn-type (match-string 1))  ; Capture before eval destroys match data
                             ;; Use cl-progv to establish lexical bindings
                             (value (cl-progv '(the-matrix the-row-map)
                                        (list the-matrix the-row-map)
                                      (eval (read expr) t))))
                        ;; Handle empty values according to format flags
                        (setq value (org-table-loeb--handle-empty-value value format-flags))
                        ;; Convert time values to seconds when time flags are set
                        (when has-time-flags
                          (setq value (org-table-loeb--time-to-seconds value)))
                        ;; N flag: coerce non-numeric values to 0 for Calc
                        (when force-numbers
                          (setq value (number-to-string (string-to-number value))))
                        (replace-match
                         (if (string= fn-type "get")
                             ;; Individual field: wrap in parens for Calc parse safety
                             (if (and (stringp value)
                                      (not (string-empty-p value))
                                      (string-match-p "\\\\S-" value))
                                 (format "(%s)" value)
                               (if (alist-get :keep-empty format-flags)
                                   "nan"
                                 "(0)"))
                           ;; Range result: already a Calc vector, no wrapping
                           (format "%s" value))
                         t t)))'''

# Direct line-by-line replacement
lines = content.split('\n')
output_lines = []
i = 0
while i < len(lines):
    # Look for the start of the section to replace (line 1136)
    if i >= 1135 and lines[i].strip() == ';; Evaluate Lisp expressions in the formula using lexical binding':
        # Found the start - replace the next 14 lines
        output_lines.append(lines[i])  # Comment line
        i += 1
        # Skip and replace next 13 lines
        output_lines.extend([
            '                    (while (re-search-forward "(org-table-loeb--\\\\(get\\\\|expand-[a-z]+-range\\\\)[^)]+)" nil t)',
            '                      (let* ((expr (match-string 0))',
            '                             (fn-type (match-string 1))  ; Capture before eval destroys match data',
            '                             ;; Use cl-progv to establish lexical bindings',
            '                             (value (cl-progv \'(the-matrix the-row-map)',
            '                                        (list the-matrix the-row-map)',
            '                                      (eval (read expr) t))))',
            '                        ;; Handle empty values according to format flags',
            '                        (setq value (org-table-loeb--handle-empty-value value format-flags))',
            '                        ;; Convert time values to seconds when time flags are set',
            '                        (when has-time-flags',
            '                          (setq value (org-table-loeb--time-to-seconds value)))',
            '                        ;; N flag: coerce non-numeric values to 0 for Calc',
            '                        (when force-numbers',
            '                          (setq value (number-to-string (string-to-number value))))',
            '                        (replace-match',
            '                         (if (string= fn-type "get")',
            '                             ;; Individual field: wrap in parens for Calc parse safety',
            '                             (if (and (stringp value)',
            '                                      (not (string-empty-p value))',
            '                                      (string-match-p "\\\\S-" value))',
            '                                 (format "(%s)" value)',
            '                               (if (alist-get :keep-empty format-flags)',
            '                                   "nan"',
            '                                 "(0)"))',
            '                           ;; Range result: already a Calc vector, no wrapping',
            '                           (format "%s" value))',
            '                         t t)))'
        ])
        # Skip the original 13 lines (i+1 to i+13)
        i += 14
    else:
        output_lines.append(lines[i])
        i += 1

# Write back
with open('org-table-loeb.el', 'w') as f:
    f.write('\n'.join(output_lines))

print("Edit completed")
