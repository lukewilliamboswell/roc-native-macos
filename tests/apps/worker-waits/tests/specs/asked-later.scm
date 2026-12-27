; The clock of a job starts when the page asks for it, also when a timer that is
; due in the middle of a step is what asks.
(test "asked-later"
  (setup (worker-pool 1))
  (expect-jobs :timeout 1)
  (steps
    (click (button "Nap five seconds from now"))
    (advance-time 10000)
    (advance-time 4999)
    (expect-absent (text "Timed out"))
    (expect-workers :timed-out 0 :waiting 1)
    (advance-time 1)
    (expect-visible (text "Timed out"))
    (expect-workers :timed-out 1 :stopped 1 :lost 0)))
