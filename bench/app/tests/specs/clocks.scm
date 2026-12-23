; A job reads the clock as often as the size says and draws as many random
; bytes, so what it allocates grows with the calls and the bytes alone.
(test "clocks"
  (setup
    (local-storage "bench-scenario" "clocks")
    (worker-pool 1)
    (sizes "bench-size" 100 1000 10000))
  (steps
    (click (button "Read"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "Read every time"))))
