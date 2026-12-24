(test "new to-do from File"
  (steps
    (await-work)
    (fill (text-field "New to-do") "Write a note")
    (menu "File" "New To-Do")
    (expect-checked (checkbox "Write a note") false)
    (expect-text (text-field "New to-do") "")
    (await-work)))
