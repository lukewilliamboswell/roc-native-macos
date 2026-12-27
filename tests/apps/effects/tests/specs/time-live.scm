(test "live time keeps HTTP held"
  (setup
    (live-effects time))
  (steps
    (click (button "Start effects"))
    (wait 300)
    (expect-visible (text "Timer answered on the real clock"))
    (expect-visible (text "HTTP is idle"))
    (expect-pending-effects 1)
    (expect-request 1 :url "http://127.0.0.1:9/local-only")))
