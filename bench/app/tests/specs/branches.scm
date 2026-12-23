; Every row shows one of two and one of three branches. The list makes each
; branch once and fills it in for a row, so a branch that a row shows costs one
; command however many rows there are.
(test "branches"
  (setup
    (local-storage "bench-scenario" "branches")
    (sizes "bench-size" 16 64 256))
  (limits
    (growth 2 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (expect-growth linear)
    (expect-visible (text "Row 15"))
    (expect-absent (text "Item 0 is 1"))
    (mark-metrics)
    ; The first row gets its count and another word.
    (click (button "Change one"))
    (expect-growth constant)
    (expect-metric-delta branches_filled 2)
    (expect-metric-delta rows_created 0)
    (expect-visible (text "Item 0 is 1"))
    (expect-visible (text "one"))
    (mark-metrics)
    (click (button "Change all"))
    (expect-growth linear)
    (expect-metric-delta rows_created 0)
    (expect-visible (text "Item 1 is 1"))
    (expect-visible (text "Item 15 is 1"))
    (expect-visible (text "two"))
    (mark-metrics)
    ; A row that moves keeps its branches.
    (click (button "Reorder"))
    (expect-growth linear)
    (expect-metric-delta branches_filled 0)
    (expect-visible (text "Item 1 is 1"))
    (click (button "Filter"))
    (expect-growth linear)
    (expect-absent (text "Item 1 is 1"))
    (click (button "Filter"))
    (expect-growth linear)
    (expect-visible (text "Item 1 is 1"))))
