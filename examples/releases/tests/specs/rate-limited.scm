(test "rate-limited"
  (setup (initial-time 52000000))
  (steps
    (click (button "Load"))
    (expect-request 1 :method "GET" :url "https://api.github.com/repos/roc-lang/roc/releases" :timeout 10000)
    (stub-http "page" :status 403 :body "{}" :headers (("x-RateLimit-Remaining" "0") ("X-ratelimit-reset" "52320")))
    (run-effect 1)
    (await-work)
    (expect-visible (text "GitHub allows 60 requests an hour without signing in. Try again at 14:32 UTC."))
    (click (button "Retry"))
    (stub-http "page" :status 429 :body "{}" :headers (("x-ratelimit-remaining" "0") ("X-RateLimit-Reset" "51999")))
    (run-effect 2)
    (await-work)
    (expect-visible (text "GitHub allows 60 requests an hour without signing in. Try again soon."))))
