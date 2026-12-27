(test "live HTTP keeps the timer virtual"
  (setup
    (live-effects http))
  (steps
    (click (button "Start effects"))
    ; The request takes a number whether it is live or denied.
    ; Only the virtual timer can be pending in this ledger.
    (expect-visible (text "Timer is idle"))
    (expect-pending-effects 1)
    (advance-time 49)
    (expect-visible (text "Timer is idle"))
    (advance-time 1)
    (expect-visible (text "Timer answered at 50"))
    (expect-pending-effects 0)))
