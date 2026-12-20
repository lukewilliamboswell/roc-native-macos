; Boot with a multiline title and rewrite its line by toggling the task.
; Reload checks that the app saved its complete title, state and neighbors.
(test "saved"
  (setup
    (local-storage "todos" "todos/1\n18446744073709551615:-Pack tea\\nBring mug\\\\ lid\ncorrupt line\n18446744073709551615:+Water the plants"))
  (steps
    (expect-visible (checkbox "Pack tea\nBring mug\\ lid"))
    (toggle (checkbox "Pack tea\nBring mug\\ lid"))
    (expect-accessible (button "Remove Water the plants") :label "Remove Water the plants" :help "Remove Water the plants")
    (click (button "Remove Water the plants"))
    (fill (text-field) "Book a haircut")
    (submit (text-field))
    (choose "Done")
    (expect-absent (checkbox "Book a haircut"))
    (reload)
    (expect-text (segmented) "All")
    (expect-visible (text "1 of 2 left"))
    (expect-checked (checkbox "Pack tea\nBring mug\\ lid") true)
    (expect-checked (checkbox "Book a haircut") false)
    (expect-absent (checkbox "Water the plants"))
    (expect-tab-order
      (text-field "New to-do") (button "Add") (segmented) (checkbox "Mark all as done")
      (checkbox "Pack tea\nBring mug\\ lid") (editable-text "Pack tea\nBring mug\\ lid") (button "Remove Pack tea\nBring mug\\ lid") (button "Details for Pack tea\nBring mug\\ lid")
      (checkbox "Book a haircut") (editable-text "Book a haircut") (button "Remove Book a haircut") (button "Details for Book a haircut")
      (button "Clear Completed"))))
