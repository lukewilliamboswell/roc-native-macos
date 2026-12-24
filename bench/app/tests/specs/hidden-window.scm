; A window is hidden while its texts change. Nobody sees them, so none is measured or laid
; out until the window shows, and then once for all that changed.
(test "hidden window"
  (setup
    (local-storage "bench-scenario" "hidden-window")
    (sizes "bench-size" 64 512 4096))
  (limits
    (growth 3 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (expect-growth linear)
    (menu-button (status-item "Bench item") "Hide or show")
    (expect-growth constant)
    (expect-work (layout-pass = 0) (fitting-size = 0))
    (expect-window hidden)
    (menu-button (status-item "Bench item") "Change one")
    (expect-growth constant)
    (expect-work (layout-pass = 0) (fitting-size = 0))
    (menu-button (status-item "Bench item") "Hide or show")
    (expect-growth constant)
    (expect-work (layout-pass <= 1) (view-create = 0))
    (expect-visible (text "Item 0 is 1"))
    (menu-button (status-item "Bench item") "Hide or show")
    (expect-growth constant)
    (menu-button (status-item "Bench item") "Change all")
    (expect-growth linear)
    (expect-work (layout-pass = 0) (fitting-size = 0) (view-create = 0))
    (menu-button (status-item "Bench item") "Hide or show")
    (expect-growth linear)
    (expect-work (layout-pass <= 1) (view-create = 0))
    (expect-visible (text "Item 0 is 2"))))
