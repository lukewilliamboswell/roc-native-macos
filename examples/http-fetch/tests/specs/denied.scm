(test "request outside the app's origins"
  (steps
    (fill (text-field) "https://example.org/")
    (click (button "Fetch"))
    (expect-denied 1)
    (expect-pending-effects 0)
    (expect-visible (text "NETWORK"))
    (expect-visible (text "#1: https://example.org/ is not an origin this app grants in Grants.http"))))
