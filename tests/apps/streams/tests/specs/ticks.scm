; A stream that waits between updates moves with the spec's clock. await-work goes
; on while the job sleeps with nothing unread.
(test "ticks"
  (setup (worker-pool 1))
  (steps
    (click (button "Three ticks"))
    (await-work)
    (expect-visible (text "Seen: 0"))
    (expect-visible (text "Open"))
    (expect-workers :running 1 :waiting 1)
    (advance-time 60000)
    (await-work)
    (expect-visible (text "Seen: 1"))
    (advance-time 60000)
    (await-work)
    (expect-visible (text "Seen: 2"))
    (expect-visible (text "Open"))
    (advance-time 60000)
    (await-work)
    (expect-visible (text "Seen: 3"))
    (expect-visible (text "Ended"))
    (expect-workers :running 0 :answered 1)))
