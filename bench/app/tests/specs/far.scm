; Rows far down a windowed list are made when they come into sight.
(test "far"
  (setup
    (local-storage "bench-scenario" "list")
    (local-storage "bench-size" "200000"))
  (limits
    (mount 1 :mount-or-window 11 :fix "plans/collections/14-bench-a-million-records.md"))
  (steps
    (mark-metrics)
    (scroll (list 1) 199999)
    (expect-work (row-materialize >= 1) (row-materialize <= 150))
    (expect-metric-delta-at-most rows_created 150)
    (expect-visible (text "Item 199999"))
    (select (list-row 200000))
    (expect-selected (list-row 200000) true)
    (expect-visible (text "Selected 199999"))
    (scroll (list 1) 100000)
    (expect-visible (text "Item 100000"))
    (expect-metric-delta-at-most rows_created 300)))
