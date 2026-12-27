(test "gestures on an empty list select nothing"
  (setup (local-storage "gallery-page" "list-empty"))
  (steps
    (expect-visible (text "0 selected"))
    (focus (list "Several rows"))
    (select-all)
    (press "ArrowDown")
    (press "Enter")
    (expect-visible (text "0 selected"))))
