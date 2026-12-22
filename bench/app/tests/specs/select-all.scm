; Select All covers every row in one turn, and draws nothing out of sight. The
; last range adds two rows and takes out two, so it must not pay for those
; already selected.
(test "select-all"
  (setup
    (local-storage "bench-scenario" "table")
    (sizes "bench-size" 2000 20000 200000))
  (limits
    (event 2 :engine-and-roc 38 :fix "plans/collections/16-selection-ranges.md")
    (growth 2 :allocated-bytes 1.1 :fix "plans/collections/16-selection-ranges.md")
    (growth 3 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (expect-growth linear)
    (select (list-row 1))
    (expect-visible (text "1 selected"))
    (mark-metrics)
    (select-all)
    (expect-growth constant)
    (expect-visible (text "All selected"))
    (expect-selected (list-row 5) true)
    (expect-metric-delta-at-most turns 2)
    (expect-metric-delta-at-most rows_created 0)
    (expect-metric-delta-at-most rows_removed 0)
    (expect-metric-delta-at-most patches_emitted 150)
    (select (list-row 3) :command)
    (select (list-row 4) :command)
    (select (list-row 5) :command)
    (select (list-row 3) :command)
    (expect-selected (list-row 5) false)
    (mark-metrics)
    (select (list-row 5) :shift)
    (expect-growth constant)
    (expect-visible (text "All but 2 selected"))
    (expect-selected (list-row 2) false)
    (expect-selected (list-row 5) true)
    (expect-metric-delta-at-most turns 2)
    (expect-metric-delta-at-most rows_created 0)
    (expect-metric-delta-at-most rows_removed 0)
    (expect-metric-delta-at-most patches_emitted 150)))
