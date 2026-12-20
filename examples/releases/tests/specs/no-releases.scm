(test "no-releases"
  (steps
    (click (button "Load"))
    (expect-request 1 :method "GET" :url "https://api.github.com/repos/roc-lang/roc/releases" :timeout 10000)
    (stub-http "page" :status 200 :body "[]")
    (run-effect 1)
    (await-work)
    (expect-visible (text "This project has no releases yet."))
    (expect-pending-effects 0)))
