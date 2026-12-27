(test "submit a contact from a sheet"
  (steps
    (focus (button "New Contact…"))
    (click (button "New Contact…"))
    (expect-accessibility (window "New Contact" :enabled #f
                            (scroll-area :enabled #f
                              (text-field "Name" :value "")
                              (button "Cancel")
                              (button "Add")
                              (button "Queue Review"))))
    (expect-accessible (sheet "New Contact") :role window :label "New Contact")
    (expect-accessible (within (sheet "New Contact") (button "Add")) :role button :label "Add")
    (expect-focused (within (sheet "New Contact") (text-field "Name")))
    (expect-tab-order
      (within (sheet "New Contact") (text-field "Name"))
      (within (sheet "New Contact") (button "Cancel"))
      (within (sheet "New Contact") (button "Add"))
      (within (sheet "New Contact") (button "Queue Review")))
    (fill (within (sheet "New Contact") (text-field "Name")) "Ada")
    (submit (within (sheet "New Contact") (text-field "Name")))
    (expect-absent (sheet))
    (expect-visible (text "Contact: Ada"))
    (expect-focused (button "New Contact…"))))
