; A stop ends a read that nothing else ends, and the next job runs.
(test "stop"
  (setup (worker-pool 1) (live-effects tcp))
  (expect-jobs :cancelled 1)
  (steps
    (click (button "Hold"))
    (click (button "Cancel"))
    (await-work)
    (expect-handles :connection 0)
    (click (button "Ask"))
    (await-work)
    (expect-visible (text "How are you?"))))
