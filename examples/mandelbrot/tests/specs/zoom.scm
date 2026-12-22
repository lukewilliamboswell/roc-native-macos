(test "zoom"
  (setup (worker-pool 2))
  (expect-jobs :cancelled 60)
  (steps
    (hold-worker-replies)
    (click (button "Zoom In"))
    (expect-visible (text "Centre -0.65, 0   ·   2×"))
    (choose (segmented) "600")
    (expect-text (segmented) "600")
    (click (button "Zoom Out"))
    (await-work)
    (expect-workers :answered 40 :running 0 :queued 0)
    (expect-visible (text "Centre -0.65, 0   ·   1×"))
    (expect-text (segmented) "600")))
