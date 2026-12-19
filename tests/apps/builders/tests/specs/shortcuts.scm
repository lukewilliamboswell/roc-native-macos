; The Shortcuts page can select a row and update its count and layout.
(test "shortcuts"
  (steps
    (choose "Shortcuts")
    (expect-visible (text "0"))
    (select (list-row "Count a press"))
    (expect-visible (text "1"))
    (select (list-row "Reset the count"))
    (expect-visible (text "0"))
    (press "cmd+n" :heard true)
    (expect-visible (text "1"))
    (press "cmd+k" :heard true)
    (expect-visible (text "0"))))
