(test "required-name"
  (steps
    (click (button "New Contact"))
    (fill (text-field "Name") "   ")
    (click (button "Save"))
    (expect-visible (text "Enter a name."))
    (expect-visible (text "200 of 200"))
    (fill (text-field "Name") "Mina Example")
    (click (button "Save"))
    (expect-absent (text "Enter a name."))
    (expect-visible (text "201 of 201"))))
