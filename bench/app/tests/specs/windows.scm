; Each item is a window of its own.
(test "windows"
  (setup
    (local-storage "bench-scenario" "windows")
    (sizes "bench-size" 3 12 48))
  (limits
    (growth 3 :allocated-bytes 1.3 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (expect-growth linear)
    (expect-absent (window "Window 1"))
    (click (button "Toggle"))
    (expect-growth linear)
    (expect-visible (window "Window 1"))
    (click (button "Change one"))
    (expect-growth constant)
    (expect-visible (text "Item 0 is 1"))
    (click (button "Change all"))
    (expect-growth linear)
    (expect-visible (text "Item 1 is 1"))
    (click (button "Toggle"))
    (expect-growth linear)
    (expect-absent (window "Window 1"))))
