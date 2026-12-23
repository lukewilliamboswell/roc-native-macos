; While a spec holds them, a stream sends until its job has 256 updates unread and
; waits. The page then gets them in a few turns, each number once and in order. The
; main thread wakes to start the job, for the first update and for the end, however
; many come between, and after the hold at most twice for each turn: when an update
; comes and at its frame.
(test "count"
  (setup
    (worker-pool 1)
    (hold-worker-replies))
  (steps
    (click (button "Count to 256"))
    (await-work)
    (expect-visible (text "Seen: 256"))
    (expect-visible (text "Ended"))
    (expect-work (update-sent = 256) (update-given = 256) (update-wait = 0) (roc-turn = 2) (main-wake = 3))
    (hold-worker-replies)
    (click (button "Count to 1024"))
    (await-work)
    (expect-visible (text "Seen: 1024"))
    (expect-visible (text "Ended"))
    (expect-work (update-sent = 1024) (update-given = 1024) (update-wait >= 1) (update-wait <= 33) (roc-turn <= 34) (main-wake <= 68))
    (hold-worker-replies)
    (click (button "Count to 4096"))
    (await-work)
    (expect-visible (text "Seen: 4096"))
    (expect-visible (text "Ended"))
    (expect-work (update-sent = 4096) (update-given = 4096) (update-wait >= 1) (update-wait <= 129) (roc-turn <= 130) (main-wake <= 260))
    (expect-workers :answered 3 :lost 0 :stopped 0 :running 0)))
