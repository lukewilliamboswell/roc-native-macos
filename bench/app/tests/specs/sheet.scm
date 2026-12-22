; A sheet with a list of plain views.
(test "sheet"
  (setup
    (local-storage "bench-scenario" "sheet")
    (sizes "bench-size" 16 64 256))
  (limits
    (growth 3 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record")
    (growth 3 :view-measure 1.1 :fix "plans/foundation/14-lay-out-only-what-changed.md"))
  (steps
    (expect-growth linear)
    (expect-absent (sheet))
    (click (button "Open"))
    (expect-growth linear)
    (expect-visible (within (sheet) (text "Item 15")))
    (click (button "Change first"))
    (expect-growth constant)
    (expect-visible (text "Item 0 is 1"))
    (click (button "Close"))
    (expect-growth linear)
    (expect-absent (sheet))))
