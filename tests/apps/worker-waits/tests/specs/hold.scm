; Three jobs wait with a file half written while another job answers. Its answer
; stops them, and the host closes and removes their files.
(test "hold"
  (setup (worker-pool 1))
  (expect-jobs :cancelled 3)
  (steps
    (click (button "Hold three files"))
    (await-work)
    (expect-visible (text "Counted"))
    (expect-workers :running 0 :answered 1 :stopped 3 :lost 0)
    (expect-handles :file 0)))
