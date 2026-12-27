(test "denial keeps its effect number"
  (steps
    (fill (text-field) "https://example.org/")
    (click (button "Fetch"))
    (expect-denied 1)
    (fill (text-field) "https://example.com/")
    (click (button "Fetch"))
    (expect-request 2 :url "https://example.com/")
    (stub-http "ok" :status 200 :body "Second request")
    (run-effect 2)
    (await-work)
    (expect-visible (text "Second request"))
    (expect-pending-effects 0)))
