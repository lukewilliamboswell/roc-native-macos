; An interval in every row, and all but the first are due together.
(test "timers-together"
  (setup
    (local-storage "bench-scenario" "timers")
    (sizes "bench-size" 64 128 256))
  (limits
    (growth 2 :allocated-bytes 1.3 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (expect-growth linear)
    (tick-interval 1000)
    (expect-growth linear)
    (expect-visible (text "Item 1 is 1"))
    (expect-visible (text "Item 15 is 1"))))
