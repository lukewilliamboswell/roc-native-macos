; With a single worker, a new place stops a running stream and drops its queue.
(test "supersede"
  (setup (worker-pool 1))
  (expect-jobs :cancelled 6)
  (steps
    (await-work)
    (hold-answers)
    (choose (dropdown) "Seahorse Valley")
    (choose (dropdown) "Elephant Valley")
    (expect-announcements 1)
    (await-work)
    (expect-workers :limit 1 :running 0 :queued 0 :stopped 1 :lost 0)
    (expect-text (dropdown) "Elephant Valley")
    (expect-announcement 2 "Drawn in 3 passes and 0 ms of work")
    (expect-announcements 2)
    (expect-visible (text "Drawn in 3 passes and 0 ms of work"))))
