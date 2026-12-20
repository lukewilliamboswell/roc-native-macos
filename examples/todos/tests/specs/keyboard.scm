; Type the fixtures once, then complete and remove both items by key.
(test "keyboard"
  (steps
    (focus (text-field "What needs doing?"))
    (expect-focused (text-field "What needs doing?"))
    (fill (text-field) "Buy milk")
    (press "Enter")
    (fill (text-field) "Walk the dog")
    (press "Enter")
    (expect-tab-order
      (text-field "What needs doing?") (button "Add") (segmented)
      (checkbox "Buy milk") (button "Remove" 1)
      (checkbox "Walk the dog") (button "Remove" 2))
    ; Space acts on the focused native checkbox, then on the Remove button.
    (focus (checkbox "Buy milk"))
    (press " ")
    (expect-checked (checkbox "Buy milk") true)
    (focus (button "Remove" 1))
    (press " ")
    (expect-absent (checkbox "Buy milk"))
    ; Focus follows the next row into the gap, then wraps after the last row.
    (expect-focused (checkbox "Walk the dog"))
    (press " ")
    (expect-checked (checkbox "Walk the dog") true)
    (focus (button "Remove"))
    (press " ")
    (expect-visible (text "Nothing to do"))
    (expect-focused (text-field "What needs doing?"))))
