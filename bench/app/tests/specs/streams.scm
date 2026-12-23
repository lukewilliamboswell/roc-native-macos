; Many jobs stream at once. Each stream has a turn in a frame, and all of them
; share the frame's layout. There are more jobs than places at every size, so jobs
; also wait for a place until others wait for the clock. How many wakes of the main
; thread they share depends on when they run. A stream can cause two in each step: a
; place and its first update, an update and its frame, or its last wait and its end.
(test "streams"
  (setup
    (local-storage "bench-scenario" "streams")
    (worker-pool 4)
    (hold-answers)
    (sizes "bench-size" 8 16 32))
  (steps
    (click (button "Open"))
    (await-work)
    (expect-growth linear (main-wake <= 2 :times size))
    (expect-visible (text "All came"))
    (advance-time 60000)
    (await-work)
    (expect-growth linear (main-wake <= 2 :times size))
    (expect-visible (text "One more came of each"))
    ; A job's own work counts in the step in which the page takes its
    ; answer. The ends come in a fixed order, because what each costs depends on
    ; which requests are open.
    (hold-answers)
    (advance-time 60000)
    (await-work)
    (expect-growth linear (main-wake <= 2 :times size))
    (expect-visible (text "One more came of each"))))
