; A popover with a list of plain views.
(test "popover"
  (setup
    (local-storage "bench-scenario" "popover")
    (sizes "bench-size" 16 64 256))
  (limits
    (event 1 :whole-turn 37 :fix "plans/foundation/14-lay-out-only-what-changed.md")
    (event 2 :whole-turn 25 :fix "plans/foundation/14-lay-out-only-what-changed.md")
    (growth 3 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record")
    (growth 3 :view-measure 1.1 :fix "plans/foundation/14-lay-out-only-what-changed.md"))
  (steps
    (expect-growth linear)
    (expect-absent (popover))
    (click (button "Open"))
    (expect-growth linear)
    (expect-visible (within (popover) (text "Item 15")))
    (click (button "Change one"))
    (expect-growth constant)
    (expect-visible (text "Item 0 is 1"))
    (click (button "Open"))
    (expect-growth linear)
    (expect-absent (popover))))
