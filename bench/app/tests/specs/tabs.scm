; The windows of the items become tabs of one, and only the one that shows is
; laid out. AppKit asks each button of the tab bar for its size when a tab is
; chosen, so that part grows with the tabs.
(test "tabs"
  (setup
    (local-storage "bench-scenario" "windows")
    (sizes "bench-size" 2 8 32))
  (limits
    (growth 4 :allocated-bytes 0.9 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (click (button "Toggle"))
    (activate-window (window "Window 0"))
    (merge-windows)
    (expect-growth linear)
    (activate-window (window "Window 1"))
    (expect-growth linear)
    (expect-work (layout-pass <= 1) (view-create = 0))
    (activate-window (window "Window 0"))
    (expect-growth linear)
    (expect-work (layout-pass <= 1) (view-create = 0))
    (click (button "Change one"))
    (expect-growth constant)
    (click (button "Change all"))
    (expect-growth linear)
    (expect-work (layout-pass <= 2))
    (expect-text (text "Item 1 is 1") "Item 1 is 1")
    (move-tab-to-window (window "Window 1"))
    (expect-growth linear)))
