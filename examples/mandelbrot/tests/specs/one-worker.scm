; The seven streams of the first view draw the same picture on one worker as on the
; two of the home spec.
(test "one worker"
  (setup (worker-pool 1))
  (steps
    (await-work)
    (expect-announcement 1 "Drawn in 3 passes and 0 ms of work")
    (expect-workers :limit 1 :running 0 :queued 0 :started 1 :answered 7 :lost 0)))
