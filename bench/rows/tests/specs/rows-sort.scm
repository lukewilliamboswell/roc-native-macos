; Reversing the full table replaces one visible window, including the
; selected key as it leaves the window and comes back into view.
(test "a key sort stays windowed at 200,000 rows"
  (setup
    (local-storage "rows-n" "200000")
    (local-storage "rows-list" "columns"))
  (limits
    (event 2 :engine-and-roc 40 :fix "plans/collections/14-bench-a-million-records.md")
    (event 3 :engine-and-roc 40 :fix "plans/collections/14-bench-a-million-records.md")
    (event 4 :engine-and-roc 40 :fix "plans/collections/14-bench-a-million-records.md"))
  (steps
    (expect-metric-delta-at-most rows_created 150)
    (expect-sort "")
    (select (list-row 1))
    (press-column "key")
    (expect-sort "key" ascending)
    (expect-visible (within (list-row 1) (text "alpha alpha 0")))
    (mark-metrics)
    (press-column "key")
    (expect-sort "key" descending)
    (expect-metric-delta-at-most rows_created 150)
    (expect-visible (within (list-row 1) (text "hotel whiskey 199999")))
    (expect-selected (list-row 1) false)
    (mark-metrics)
    (press-column "key")
    (expect-sort "key" ascending)
    (expect-metric-delta-at-most rows_created 150)
    (expect-visible (within (list-row 1) (text "alpha alpha 0")))
    (expect-selected (list-row 1) true)))
