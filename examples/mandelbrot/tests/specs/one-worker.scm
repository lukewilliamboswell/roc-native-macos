; The forty bands of the first view give the same answers on one worker as on
; the two of the home spec.
(test "one worker"
  (setup (worker-pool 1))
  (steps
    (await-work)
    (expect-announcement 1 "Drawn by 40 jobs in 0 ms of work")
    (expect-workers :limit 1 :running 0 :queued 0 :started 1 :answered 40 :lost 0)))
