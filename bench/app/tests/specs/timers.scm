; An interval in every row. The first row ticks alone, then every interval stops.
(test "timers"
  (setup
    (local-storage "bench-scenario" "timers")
    (sizes "bench-size" 64 128 256))
  (limits
    (growth 2 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record")
    (growth 2 :view-measure 1.1 :fix "plans/foundation/14-lay-out-only-what-changed.md"))
  (steps
    (expect-growth linear)
    (mark-metrics)
    (tick-interval 250)
    (expect-growth constant)
    (expect-visible (text "Item 0 is 1"))
    (expect-visible (text "Item 1"))
    (expect-metric-delta turns 1)
    (expect-metric-delta rows_created 0)
    (expect-metric-delta-at-most rows_updated 1)
    (expect-metric-delta-at-most derived_calls_into_roc 3)
    (expect-metric-delta-at-most patches_emitted 1)
    (expect-allocations-at-most :dev 82)
    (click (button "Toggle"))
    (expect-growth linear)
    (expect-visible (text "Stopped"))
    (expect-absent (text "Item 0 is 1"))))
