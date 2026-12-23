; Jobs fill every core while the page takes input. All of them still run after
; the last press, so each press met a full Mac. Such short turns get no samples:
; the made-up captures of tests/tool/observe_queries.py test what is charged.
(test "every-core"
  (setup (worker-pool 31))
  (expect-jobs :cancelled 31)
  (steps
    (click (button "Count on every core"))
    (click (button "Press"))
    (click (button "Press"))
    (click (button "Press"))
    (click (button "Press"))
    (expect-workers :running 31 :answered 0)
    (expect-visible (text "Presses: 4"))
    (click (button "Cancel"))
    (await-work)
    (expect-workers :running 0 :answered 0 :stopped 31 :lost 0)))
