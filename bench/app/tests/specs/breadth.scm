; Every row is a mounted view. The screen is shorter than the smallest page, so
; the page scrolls at each size.
(test "breadth"
  (setup
    (screen-size 900 500)
    (local-storage "bench-scenario" "breadth")
    (sizes "bench-size" 32 128 512))
  (limits
    (event 2 :whole-turn 12 :fix "plans/foundation/14-lay-out-only-what-changed.md")
    (event 3 :whole-turn 13 :fix "plans/foundation/14-lay-out-only-what-changed.md")
    (event 4 :whole-turn 15 :fix "plans/foundation/14-lay-out-only-what-changed.md")
    (event 5 :whole-turn 15 :fix "plans/foundation/14-lay-out-only-what-changed.md")
    (event 6 :whole-turn 16 :fix "plans/foundation/14-lay-out-only-what-changed.md")
    (event 7 :whole-turn 13 :fix "plans/foundation/14-lay-out-only-what-changed.md")
    (growth 2 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record")
    (growth 2 :view-measure 1.1 :fix "plans/foundation/14-lay-out-only-what-changed.md"))
  (steps
    (expect-growth linear)
    (expect-visible (text "Item 31"))
    (click (button "Change one"))
    (expect-growth constant)
    (expect-visible (text "Item 0 is 1"))
    (click (button "Change tenth"))
    (expect-growth linear)
    (expect-visible (text "Item 0 is 2"))
    (expect-visible (text "Item 30 is 1"))
    (click (button "Change all"))
    (expect-growth linear)
    (expect-visible (text "Item 1 is 1"))
    (expect-visible (text "Item 30 is 2"))
    (mark-metrics)
    (click (button "Reorder"))
    (expect-growth linear)
    ; Every row but one takes another place.
    (expect-work (arrange >= 1))
    (expect-visible (text "Item 1 is 1"))
    (click (button "Filter"))
    (expect-growth linear)
    (expect-absent (text "Item 1 is 1"))
    (expect-visible (text "Item 30 is 2"))
    (click (button "Filter"))
    (expect-growth linear)
    (expect-visible (text "Item 1 is 1"))
    ; AppKit lays every text out again for its new color. The host sends one
    ; command and sets no text.
    (click (button "Switch appearance"))
    (expect-growth linear)
    (expect-work (command-bytes <= 30) (attr-apply = 0))
    (expect-tree (window "Bench") (window :width _ :height _ :scheme dark :content-height _ :title "Bench" _))))
