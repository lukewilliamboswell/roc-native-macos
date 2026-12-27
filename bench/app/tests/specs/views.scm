; Views of mixed kinds that are made one by one: a page of them, a change of
; one or of each group, and the same views removed and made again.
(test "views"
  (setup
    (local-storage "bench-scenario" "views")
    (sizes "bench-size" 16 64 256))
  (steps
    (expect-growth linear)
    (expect-visible (text "Group 1, round 0"))
    (click (button "Change one"))
    (expect-growth constant)
    (expect-visible (text "Item 0 is 1"))
    (click (button "Change all"))
    (expect-work (view-create = 0))
    (expect-growth linear)
    (expect-visible (text "Group 0, round 1"))
    (expect-visible (text "Group 1, round 1"))
    (click (button "Toggle"))
    (expect-growth linear)
    (expect-visible (text "Views removed"))
    (expect-absent (text "Group 1, round 1"))
    (click (button "Toggle"))
    (expect-growth linear)
    (expect-visible (text "Group 1, round 1"))))
