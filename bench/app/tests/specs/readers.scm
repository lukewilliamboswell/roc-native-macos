; Every text is in one block. A write that one of them reads must find it by the
; block's index, however many there are. The exact count fails as soon as the
; engine goes over them all.
(test "readers"
  (setup
    (local-storage "bench-scenario" "readers")
    (sizes "bench-size" 64 256 1024))
  (limits
    (growth 2 :view-measure 1.1 :fix "plans/foundation/14-lay-out-only-what-changed.md"))
  (steps
    (expect-growth linear)
    (expect-visible (text "Round 0"))
    (click (button "Change all"))
    (expect-growth constant)
    (expect-work (readers-tested = 1))
    (expect-visible (text "Round 1"))))
