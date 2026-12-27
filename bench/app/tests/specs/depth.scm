; Stacks nested to a depth. The innermost text changes without a new size.
(test "depth"
  (setup
    (local-storage "bench-scenario" "depth")
    (sizes "bench-size" 8 32 128))
  (limits
    (growth 2 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (expect-growth linear)
    (expect-visible (text "Item 0"))
    (click (button "Change one"))
    (expect-growth constant)
    (expect-visible (text "Item 0 is 1"))
    (click (button "Change all"))
    (expect-growth linear)
    (expect-visible (text "Item 0 is 2"))
    (expect-visible (text "0.1"))
    (expect-visible (text "7.1"))))
