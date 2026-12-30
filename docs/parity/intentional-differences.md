# Intentional differences from the classic engine

The classic engine is the oracle.  The loeb engine differs from it only in
the points below.  None of them changes a result which the classic engine
produces for a table that is already consistent.

## DIFF-1: forward references are resolved in one recalculation

A formula may read a field which the classic engine computes later in its
fixed order (column formulas line by line, then field formulas, each group
sorted by `string<` of the target).  The classic engine then reads the value
of the previous recalculation.

    | 1 |   |   |
    #+TBLFM: $2=$3+1::$3=$1+1

- classic, one pass: `| 1 | 1 | 2 |`; classic, iterated: `| 1 | 3 | 2 |`
- loeb, one pass: `| 1 | 3 | 2 |`

The loeb result is the fixed point which `org-table-iterate` reaches with the
classic engine.  This is the purpose of the engine.  Setting
`org-table-loeb-resolve-forward-references` to nil makes one loeb pass equal
to one classic pass on every table; the differential fuzzer runs in both
settings.

Fields in a circular reference have no such fixed point within one pass and
are always computed like the classic engine computes them.

## DIFF-2: endless substitution signals an error

The classic engine rescans the text it substitutes for a reference.  A field
whose text is itself a reference to that field, for example a field
containing `$2` in column 2 read by `$4=$2+1`, makes
`org-table-eval-formula` loop forever.  The loeb engine signals
`Spreadsheet error: endless reference in "..."` after 5000 substitutions in
one formula.

When the rescanned text grows on every round (a field containing `x@1$1y`
read by `'(concat @1$1)`), the classic engine eventually fails with
`invalid-regexp "Regular expression too big"`; the loeb engine signals the
same `endless reference` error instead.

## DIFF-3: a reference to the trailing hline signals an error

When the last line of a table is an hline, a field reference to it (`@II`
in a table with a header line and a closing hline) makes
`org-table-get-range` search forward for a data line forever.  The loeb
engine signals `Reference "..." points to no table field`.

## DIFF-4: error messages carry no text properties

`Several field/range formulas try to set @R$C` is signaled with the same
text, without the `:orig-eqn` text property which the classic engine leaves
on part of the message.

## DIFF-5: a Lisp formula is evaluated once per pass, in dependency order

Lisp formulas with side effects observe a different evaluation order than
the line-by-line order of the classic engine, and point is in the target
field but the fields around it still hold their old text.  Formulas should
read other fields through references, not through the buffer.

## DIFF-6: optional strictness about cycles

With `org-table-loeb-allow-cycles` set to nil (not the default), a circular
reference, including a formula reading its own field, signals a `user-error`
naming the fields.  `org-table-loeb-show-cycles` lists them without
recalculating.

## DIFF-7: where exhausted Lisp nesting surfaces

Not intentional, but unavoidable.  A symbolic Calc result can double in size
on every pass (`$2=$1*@#-$0` over text fields).  After a few passes Calc
exceeds `max-lisp-eval-depth`.  Whether that happens inside Calc, giving
`#ERROR` in the field, or just outside it, signaling
`excessive-lisp-nesting`, depends on how deep the call stack already is,
and the two engines call Calc from different depths.  The same holds for
the classic engine alone when it is byte-compiled or not, or called from
a deeper stack.  The differential fuzzer reports such seeds as skipped
rather than comparing them.
