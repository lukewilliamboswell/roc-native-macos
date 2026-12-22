; Select All covers every row in one turn. The rows-many-all specs differ only
; in the size of the list, so turns, rows or commands that grow with it fail.
; The last range adds two rows and takes out two, and has no limit of its own,
; so it must not pay for those already selected.
(test "select all 20000 rows"
  (setup
    (local-storage "rows-n" "20000")
    (local-storage "rows-list" "many"))
  (steps
    (select (list-row 1))
    (expect-visible (text "1 selected"))
    (mark-metrics)
    (select-all)
    (expect-visible (text "20000 selected"))
    (expect-metric-delta-at-most turns 2)
    (expect-metric-delta-at-most rows_created 0)
    (expect-metric-delta-at-most rows_removed 0)
    (expect-metric-delta-at-most patches_emitted 150)
    (select (list-row 3) :command)
    (select (list-row 4) :command)
    (select (list-row 5) :command)
    (select (list-row 3) :command)
    (expect-visible (text "19998 selected"))
    (mark-metrics)
    (select (list-row 5) :shift)
    (expect-visible (text "19998 selected"))
    (expect-selected (list-row 2) false)
    (expect-selected (list-row 5) true)
    (expect-metric-delta-at-most turns 2)
    (expect-metric-delta-at-most rows_created 0)
    (expect-metric-delta-at-most rows_removed 0)
    (expect-metric-delta-at-most patches_emitted 150)))
