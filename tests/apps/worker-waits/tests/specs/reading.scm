; A job reads 64 MiB again and again. The stop comes while the host reads, ends
; the job when the read returns, and leaves the thread and the page as they were.
(test "reading"
  (setup (worker-pool 2) (live-effects time))
  (expect-jobs :cancelled 1)
  (steps
    (click (button "Read a large file"))
    (await-work)
    (expect-visible (text "Counted"))
    (expect-workers :running 0 :queued 0 :answered 2 :stopped 1 :lost 0)
    (click (button "Four naps"))
    (await-work)
    (expect-visible (text "Naps: 4"))
    (expect-workers :running 0 :answered 6 :stopped 1 :lost 0)
    ; The page let go of the large file.
    (expect-handles :file 0)))
