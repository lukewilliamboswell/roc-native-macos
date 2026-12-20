(test "Escape chooses the Cancel button and dismiss sends cancel"
  (steps
    (click (button "New Contact…"))
    (press "Escape")
    (expect-visible (text "Cancel button"))
    (expect-absent (sheet))
    (click (button "New Contact…"))
    (dismiss (sheet))
    (expect-visible (text "Cancel handler"))
    (expect-absent (sheet))))
