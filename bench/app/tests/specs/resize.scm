; A window gets another width, as it does for each frame while a person drags
; its edge. Every row gets another frame, and only the text that wraps is
; measured.
(test "resize"
  (setup
    (local-storage "bench-scenario" "resize")
    (sizes "bench-size" 48 192 768))
  (limits
    (growth 5 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (expect-growth linear)
    (scroll-to (text "Item 47"))
    (expect-visible (text "Item 47"))
    (window-size 860 640)
    (expect-growth constant)
    (window-size 800 640)
    (expect-growth constant)
    (window-size 700 640)
    (expect-growth constant)
    (scroll-to (text "Item 47"))
    (expect-visible (text "Item 47"))
    (click (button "Change one"))
    (expect-growth constant)
    (scroll-to (text "Item 0 is 1"))
    (expect-visible (text "Item 0 is 1"))))
