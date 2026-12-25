(test "http-error"
  (steps
    (click (button "Load"))
    (expect-request 1 :method "GET" :url "https://api.github.com/repos/roc-lang/roc/releases" :timeout 10000)
    (stub-http "page" :status 503 :body "Unavailable")
    (run-effect 1)
    (await-work)
    (expect-announcement 1 "GitHub returned HTTP 503, so check the project name or try again later." :politeness polite)
    (expect-announcements 1)
    (expect-visible (text "GitHub returned HTTP 503, so check the project name or try again later."))
    (expect-pending-effects 0)))
