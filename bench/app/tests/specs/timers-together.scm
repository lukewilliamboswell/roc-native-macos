; An interval in every row, and all but the first are due together.
(test "timers-together"
  (setup
    (local-storage "bench-scenario" "timers")
    (sizes "bench-size" 16 32 64))
  (limits
    (growth 2 :allocated-bytes 1.7 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record")
    (growth 2 :view-measure 1.9 :fix "plans/foundation/14-lay-out-only-what-changed.md"))
  (steps
    (expect-growth linear)
    (tick-interval 1000)
    (expect-growth linear)
    (expect-visible (text "Item 1 is 1"))
    (expect-visible (text "Item 15 is 1"))))
