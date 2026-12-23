; Each job writes its input while it reads it. What it reads must not change under it,
; and each of its four steps runs once.
(test "rewrite"
  (setup (worker-pool 1))
  (steps
    (choose "March")
    (click (button "Rewrite"))
    (await-work)
    (expect-visible (text "Job: Answered: [5, 9, 5, 100]"))
    (expect-visible (text "Stream: [5, 9, 5, 100]"))
    (expect-visible (text "Later: [5, 9, 5, 100]"))
    (expect-visible (text "Prepared: Answered: [5, 9, 5, 100], [5, 9, 5, 100]"))))
