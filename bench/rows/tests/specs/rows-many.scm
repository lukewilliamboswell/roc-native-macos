; Selecting beyond the first window should fetch just the affected rows.
(test "shift selects three thousand rows"
  (setup
    (local-storage "rows-n" "200000")
    (local-storage "rows-list" "many"))
  (limits
    (event 3 :main-thread 50 :fix "plans/collections/13-select-a-range-in-one-turn.md"))
  (steps
    (expect-metric-delta-at-most rows_created 150)
    (select (list-row 1))
    (expect-visible (text "1 selected"))
    (mark-metrics)
    (select (list-row 3000) :shift)
    (expect-work (row-materialize <= 150))
    (expect-visible (text "3000 selected"))
    (expect-metric-delta-at-most rows_created 3150)))
