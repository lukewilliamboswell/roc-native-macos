(test "timeout"
  (steps
    (click (button "Load"))
    (expect-request 1 :method "GET" :url "https://api.github.com/repos/roc-lang/roc/releases" :timeout 10000)
    (advance-time 9999)
    (expect-pending-effects 1)
    (advance-time 1)
    (expect-pending-effects 0)
    (expect-visible (text "GitHub did not answer in 10 seconds."))
    (click (button "Retry"))
    (expect-pending-effects 1)
    (fail-http "offline" :kind network :detail "Offline")
    (run-effect 2)
    (expect-visible (text "Could not reach GitHub, so check your connection and try again."))))
