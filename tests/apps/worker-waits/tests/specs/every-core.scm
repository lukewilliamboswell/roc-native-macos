; Jobs fill every core while the page takes input. The recording of this spec
; fails when they hold up a turn.
(test "every-core"
  (setup (worker-pool 31))
  (expect-jobs :cancelled 31)
  (steps
    (click (button "Endless jobs on every core"))
    (expect-workers :running 31)
    (click (button "Press"))
    (click (button "Press"))
    (click (button "Press"))
    (click (button "Press"))
    (click (button "Press"))
    (click (button "Press"))
    (click (button "Press"))
    (click (button "Press"))
    (expect-visible (text "Presses: 8"))
    (expect-workers :running 31)
    (click (button "Cancel"))
    (await-work)
    (expect-workers :running 0 :answered 0 :stopped 31 :lost 0)))
