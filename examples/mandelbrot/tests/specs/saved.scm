; Reload under the spec's simulated local storage with a customised view.
(test "saved"
  (setup
    (worker-pool 2)
    (hold-answers)
    (local-storage "mandelbrot-view" "1;-0.65;0;1.7;320;200;600"))
  (expect-jobs :cancelled 14)
  (steps
    (expect-text (segmented) "600")
    (expect-visible (text "Centre -0.65, 0   ·   2×"))
    (click (button "Zoom In"))
    (choose (segmented) "100")
    (await-work)
    (reload)
    (await-work)
    (expect-text (segmented) "100")
    (expect-visible (text "Centre -0.65, 0   ·   4×"))
    (expect-visible (text "Drawn in 3 passes and 0 ms of work"))))
