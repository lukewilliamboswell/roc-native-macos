; Begin one power of two above the last representable zoom.
(test "too deep"
  (setup
    (worker-pool 2)
    (local-storage "mandelbrot-view" "1;-0.65;0;9e-11;320;200;250"))
  (steps
    (await-work)
    (expect-disabled (button "Zoom In") false)
    (click (button "Zoom In"))
    (await-work)
    (expect-disabled (button "Zoom In") true)
    (expect-visible (text "This is as far as the numbers go"))
    (press "=" :heard true)
    (await-work)
    (expect-workers :answered 14)
    (click (button "Zoom Out"))
    (await-work)
    (expect-disabled (button "Zoom In") false)
    (expect-absent (text "This is as far as the numbers go"))))
