(test "not-json"
  (steps
    (click (button "Load"))
    (expect-request 1 :method "GET" :url "https://api.github.com/repos/roc-lang/roc/releases" :timeout 10000)
    (stub-http "page" :status 200 :body "{\"x\":")
    (run-effect 1)
    (await-work)
    (expect-visible (text "This is not a list of releases."))
    (click (button "Retry"))
    (stub-http "page" :status 200 :body "{\"message\":\"missing list\"}")
    (run-effect 2)
    (await-work)
    (expect-visible (text "This is not a list of releases."))
    (expect-pending-effects 0)))
