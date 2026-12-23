; With a single worker, a new place stops a running band and drops its queue.
(test "supersede"
  (setup (worker-pool 1))
  (expect-jobs :cancelled 20)
  (steps
    (await-work)
    (hold-worker-replies)
    (choose (dropdown) "Seahorse Valley")
    (choose (dropdown) "Elephant Valley")
    (expect-announcements 1)
    (await-work)
    (expect-workers :limit 1 :running 0 :queued 0 :stopped 1 :lost 0)
    (expect-text (dropdown) "Elephant Valley")
    (expect-announcement 2 "Drawn by 40 jobs in 0 ms of work")
    (expect-announcements 2)
    (expect-visible (text "Drawn by 40 jobs in 0 ms of work"))))
