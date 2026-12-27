; Save in the last window closes it. The app stays until the book has the edit.
(test "close-saves"
  (setup (worker-pool 1) (database "book" "tests/fixtures/two.db"))
  (steps
    (await-work)
    (activate (list-row "Ada Bell"))
    (await-work)
    (close-window (window "Contacts"))
    (fill (text-field "Company") "Analytical Engines")
    (hold-answers)
    (click (button "Save"))
    (expect-absent (window "Ada Bell"))
    (await-work)
    (expect-exit)))
