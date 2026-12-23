; 256 jobs wait at once on a pool of four, and one turn stops them. Then as many
; wait four times each. The three waits specs differ only in size.
(test "waits-256"
  (setup (worker-pool 4) (live-effects time) (local-storage "waits-jobs" "256"))
  (expect-jobs :cancelled 256)
  (steps
    (click (button "Stop waiting jobs"))
    (await-work)
    (expect-visible (text "All ran at once"))
    (expect-workers :running 0 :waiting 0 :queued 0 :answered 1 :stopped 256 :lost 0)
    (click (button "Nap"))
    (await-work)
    (expect-visible (text "Naps: 256"))
    (expect-workers :running 0 :waiting 0 :answered 257 :stopped 256 :lost 0)))
