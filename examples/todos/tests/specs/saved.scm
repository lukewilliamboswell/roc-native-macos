; Start with a title of two lines, and change what was saved. After a reload
; each task has its whole title, its state and its neighbors.
(test "saved"
  (setup
    (database "todos" "tests/fixtures/lines.db"))
  (steps
    (await-work)
    (expect-visible (checkbox "Pack tea\nBring mug\\ lid"))
    (toggle (checkbox "Pack tea\nBring mug\\ lid"))
    (expect-accessible (button "Remove Water the plants") :label "Remove Water the plants" :help "Remove Water the plants")
    (click (button "Remove Water the plants"))
    (fill (text-field) "Book a haircut")
    (submit (text-field))
    (choose "Done")
    (expect-absent (checkbox "Book a haircut"))
    (await-work)
    (reload)
    (await-work)
    (expect-text (segmented) "All")
    (expect-visible (text "1 of 2 left"))
    (expect-checked (checkbox "Pack tea\nBring mug\\ lid") true)
    (expect-checked (checkbox "Book a haircut") false)
    (expect-absent (checkbox "Water the plants"))
    (expect-tab-order
      (text-field "New to-do") (button "Add") (segmented) (checkbox "Mark all as done") (list "To-dos")
      (checkbox "Pack tea\nBring mug\\ lid") (button "Remove Pack tea\nBring mug\\ lid") (button "Details for Pack tea\nBring mug\\ lid")
      (checkbox "Book a haircut") (button "Remove Book a haircut") (button "Details for Book a haircut")
      (button "Clear Completed"))))
