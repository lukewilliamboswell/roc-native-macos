(test "a timer delivers while a sheet is presented"
  (steps
    (click (button "New Contact…"))
    (advance-time 49)
    (expect-absent (text "Timer completed"))
    (advance-time 1)
    (expect-visible (text "Timer completed"))
    (expect-visible (sheet "New Contact"))
    (dismiss (sheet))))
