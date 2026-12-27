; A worker keeps a file open between its jobs. A stop ends the job that uses it
; and closes the file.
(test "kept"
  (setup (worker-pool 1))
  (expect-jobs :cancelled 1)
  (steps
    (click (button "Keep a file"))
    (await-work)
    (expect-visible (text "Naps: 1"))
    (expect-handles :file 1)
    (click (button "Stop the job that keeps it"))
    (await-work)
    (expect-visible (text "Counted"))
    (expect-workers :running 0 :answered 2 :stopped 1 :lost 0)
    (expect-handles :file 0)))
