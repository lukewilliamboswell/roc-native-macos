; capture: cancelled 20
; With a single worker, a new place stops a running band and drops its queue.
(test "supersede"
  (setup (worker-pool 1))
  (steps
    (await-work)
    (choose (dropdown) "Seahorse Valley")
    (choose (dropdown) "Elephant Valley")
    (await-work)
    (expect-workers :limit 1 :running 0 :queued 0 :stopped 1 :lost 0)
    (expect-text (dropdown) "Elephant Valley")
    (expect-visible (text "Drawn by 40 jobs"))))
