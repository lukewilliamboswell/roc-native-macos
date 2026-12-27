; A sheet that nobody typed in does not stop a quit.
(test "quit under an untouched sheet"
  (steps
    (click (button "New Contact…"))
    (expect-visible (sheet "New Contact"))
    (quit)
    (expect-exit)))
