; 16 jobs wait at once on a pool of four, and one turn stops them. Then as many
; wait four times each. The three waits specs differ only in size.
(test "waits-16"
  (setup (worker-pool 4) (live-effects time) (local-storage "waits-jobs" "16"))
  (expect-jobs :cancelled 16)
  (steps
    (click (button "Stop waiting jobs"))
    (await-work)
    (expect-visible (text "All ran at once"))
    (expect-workers :running 0 :waiting 0 :queued 0 :answered 1 :stopped 16 :lost 0)
    (click (button "Nap"))
    (await-work)
    (expect-visible (text "Naps: 16"))
    (expect-workers :running 0 :waiting 0 :answered 17 :stopped 16 :lost 0)))
