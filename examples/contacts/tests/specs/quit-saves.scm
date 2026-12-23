; Quit right after Save. The app stays until the book has the edit.
(test "quit-saves"
  (setup (worker-pool 1) (database "book" "tests/fixtures/two.db"))
  (steps
    (await-work)
    (activate (list-row "Ada Bell"))
    (await-work)
    (fill (within (window "Ada Bell") (text-field "Company")) "Analytical Engines")
    (hold-answers)
    (click (within (window "Ada Bell") (button "Save")))
    (quit)
    (expect-visible (window "Contacts"))
    (await-work)
    (expect-exit)))
