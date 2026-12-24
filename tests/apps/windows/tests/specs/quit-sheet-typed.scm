; What the person typed in a sheet keeps the app open, until the sheet has gone.
(test "quit under a sheet with text"
  (steps
    (click (button "New Contact…"))
    (fill (within (sheet) (text-field "Name")) "Ada")
    (quit)
    (expect-text (within (sheet) (text-field "Name")) "Ada")
    (click (within (sheet) (button "Add")))
    (expect-visible (text "Contact: Ada"))
    (quit)
    (expect-exit)))
