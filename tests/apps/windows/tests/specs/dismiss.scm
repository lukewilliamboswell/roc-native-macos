(test "dismiss a sheet without saving a draft"
  (steps
    (click (button "New Contact…"))
    (fill (within (sheet) (text-field "Name")) "Discard me")
    (dismiss (sheet "New Contact"))
    (expect-absent (sheet "New Contact"))
    (expect-visible (text "Contact: None"))
    (click (button "New Contact…"))
    (expect-text (within (sheet) (text-field "Name")) "")
    (dismiss (sheet))
    (expect-absent (sheet))))
