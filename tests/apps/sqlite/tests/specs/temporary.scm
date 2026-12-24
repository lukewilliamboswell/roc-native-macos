; A temporary database is apart from the app's own of the same name. It stays
; while no job has it open, and also when the page reloads.
(test "temporary"
  (setup (worker-pool 1))
  (steps
    (click (button "Visit"))
    (await-work)
    (click (button "Visit for this run"))
    (await-work)
    (expect-visible (text "This run: [[Int(1)]]"))
    (expect-handles :database 0)
    (click (button "Visit for this run"))
    (await-work)
    (expect-visible (text "This run: [[Int(2)]]"))
    (reload)
    (click (button "Visit for this run"))
    (await-work)
    (expect-visible (text "This run: [[Int(3)]]"))))
