(test "live HTTP keeps the timer virtual"
  (setup
    (live-effects http))
  (steps
    (click (button "Start effects"))
    ; The live handler rejects the relative URL without a network connection.
    (expect-visible (text "HTTP answered"))
    (expect-visible (text "Timer is idle"))
    (expect-pending-effects 1)
    (advance-time 49)
    (expect-visible (text "Timer is idle"))
    (advance-time 1)
    (expect-visible (text "Timer answered at 50"))
    (expect-pending-effects 0)))
