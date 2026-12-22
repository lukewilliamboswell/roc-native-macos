; A form of labelled text fields.
(test "form"
  (setup
    (local-storage "bench-scenario" "form")
    (sizes "bench-size" 16 64 256))
  (limits
    (mount 1 :mount-or-window 60 :fix "plans/foundation/14-lay-out-only-what-changed.md")
    (event 1 :whole-turn 140 :fix "plans/foundation/14-lay-out-only-what-changed.md")
    (event 2 :whole-turn 135 :fix "plans/foundation/14-lay-out-only-what-changed.md")
    (event 3 :whole-turn 135 :fix "plans/foundation/14-lay-out-only-what-changed.md")
    (growth 2 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record")
    (growth 3 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record")
    (growth 2 :view-measure 1.1 :fix "plans/foundation/14-lay-out-only-what-changed.md")
    (growth 3 :view-measure 1.1 :fix "plans/foundation/14-lay-out-only-what-changed.md"))
  (steps
    (expect-growth linear)
    (fill (text-field "Field 3") "7")
    (expect-growth constant)
    (expect-text (text-field "Field 3") "7")
    (click (button "Change one"))
    (expect-growth constant)
    (expect-text (text-field "Field 0") "1")
    (click (button "Change all"))
    (expect-growth linear)
    (expect-text (text-field "Field 0") "2")
    (expect-text (text-field "Field 15") "1")))
