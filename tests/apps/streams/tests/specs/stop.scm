; A job that never stops sending. Leaving the scene stops it, also in its wait, and
; nothing that it sent arrives afterwards.
(test "stop"
  (setup
    (worker-pool 1)
    (hold-worker-replies))
  (expect-jobs :cancelled 2)
  (steps
    (click (button "Never end"))
    (click (button "Stop"))
    (await-work)
    (expect-visible (text "Seen: 0"))
    (expect-visible (text "Idle"))
    (expect-work (update-given = 0))
    (click (button "Never end"))
    (wait 100)
    (click (button "Count to 3"))
    (await-work)
    (expect-visible (text "Seen: 3"))
    (expect-visible (text "Ended"))
    (expect-workers :stopped 2 :running 0)))
