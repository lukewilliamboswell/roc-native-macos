; A sidebar of plain views goes and comes. AppKit moves the views that are there.
(test "sidebar"
  (setup
    (local-storage "bench-scenario" "sidebar")
    (sizes "bench-size" 48 192 768))
  (steps
    (expect-growth linear)
    (expect-visible (text "Item 0"))
    (mark-metrics)
    (press "ctrl+cmd+s")
    (expect-growth constant)
    (expect-metric-delta create_element 0)
    (expect-metric-delta patches_emitted 0)
    (expect-absent (text "Item 0"))
    (press "ctrl+cmd+s")
    (expect-growth constant)
    (expect-metric-delta create_element 0)
    (expect-metric-delta patches_emitted 0)
    (expect-visible (text "Item 0"))))
