; After a No the timer works as before, and says in the window and the menu bar that the time is up.
(test "timer-alert-denied"
  (setup (initial-time 1700000000000))
  (steps
    (choose "Timer")
    (click (button "1 min"))
    (click (button "Start"))
    (answer-notifications denied)
    (advance-time 0)
    (advance-time 60000)
    (tick-interval 47)
    (expect-no-notification "timer")
    (expect-visible (text "Time's up"))
    (expect-text (status-item "Stopwatch") "Time's up")
    (click (button "Repeat"))
    (advance-time 0)
    (expect-visible (text "1:00.00"))))
