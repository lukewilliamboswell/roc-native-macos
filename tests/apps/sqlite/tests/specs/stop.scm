; A stop ends a query that gives no row and never ends.
(test "stop"
  (setup (worker-pool 1))
  (expect-jobs :cancelled 1)
  (steps
    (click (button "Endless query"))
    (expect-workers :running 1)
    (click (button "Cancel"))
    (await-work)
    (expect-handles :database 0)
    (click (button "Cells"))
    (await-work)
    (expect-visible (text "Every cell came back"))))
