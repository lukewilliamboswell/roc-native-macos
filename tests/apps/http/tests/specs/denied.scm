(test "request outside the app's origins"
  (steps
    (fill (text-field) "https://example.org/")
    (click (button "Fetch"))
    (expect-denied 1)
    (expect-pending-effects 0)
    (expect-visible (text "NOT GRANTED"))
    (expect-visible (text "#1: Grants.http does not list this server"))))
