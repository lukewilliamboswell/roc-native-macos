; 16 jobs wait at once, each with a file half written, and one turn stops them.
; Then as many wait four times each. The three holds specs differ only in
; size.
(test "holds-16"
  (setup (worker-pool 4) (live-effects time) (local-storage "waits-jobs" "16"))
  (expect-jobs :cancelled 16)
  (steps
    (click (button "Stop jobs that hold a file"))
    (await-work)
    (expect-visible (text "All ran at once"))
    (expect-workers :running 0 :waiting 0 :queued 0 :answered 1 :stopped 16 :lost 0)
    (expect-handles :file 0)
    (click (button "Nap"))
    (await-work)
    (expect-visible (text "Naps: 16"))
    (expect-workers :running 0 :waiting 0 :answered 17 :stopped 16 :lost 0)))
