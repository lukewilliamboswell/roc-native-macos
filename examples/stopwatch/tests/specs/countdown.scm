(test "countdown"
  (steps
    (click (button "Count down"))
    ; Advance the virtual clock in steps to check both sides of the deadline.
    (advance-time 2999)
    (expect-visible (text "0:03.00"))
    (expect-absent (text "Time’s up!"))
    (advance-time 1)
    (expect-visible (text "Time’s up!"))
    (click (button "Count down"))
    (click (button "Reset"))
    (expect-cancelled 2)
    (advance-time 3000)
    (expect-visible (text "0:00.00"))
    (expect-absent (text "Time’s up!"))))
