(test "a spec without env setup ignores the inherited process environment"
  (steps
    (expect-visible (text "Uppercase: missing"))
    (expect-visible (text "Lowercase: missing"))
    (expect-visible (text "Undeclared: missing"))))
