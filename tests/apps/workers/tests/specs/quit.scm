; Quitting while jobs run stops them through teardown: the spec ends with
; a drawing under way, and the app must still exit normally.
(test "quit"
  (setup
    (worker-pool 1))
  (expect-jobs :cancelled 8)
  (steps
    (choose "Fast")
    (click (button "Zoom In"))
    (await-work)
    (click (button "Zoom In"))
    (await-work)
    (choose "Extreme")
    ; No job may answer before the next step, however fast the Mac is.
    (hold-worker-replies)
    (click (button "Draw"))
    (expect-workers :limit 1 :live 1 :running 1 :queued 7 :answered 16)))
