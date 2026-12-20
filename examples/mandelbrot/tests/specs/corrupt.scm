(test "corrupt storage falls back to Home"
  (setup
    (worker-pool 2)
    (local-storage "mandelbrot-view" "1;nan;0;1.7;320;200;600"))
  (steps
    (await-work)
    (expect-text (dropdown) "Home")
    (expect-text (segmented) "250")
    (expect-visible (text "Centre -0.65, 0   ·   1×"))))
