; The server ends. What it sent comes before its end.
(test "greeting"
  (setup (worker-pool 1) (live-effects tcp))
  (steps
    (click (button "Greeting"))
    (await-work)
    (expect-visible (text "Ok(\"hel\")\nOk(\"lo\n\")\nErr(Closed)\nErr(TooLarge({ limit: 1048576 }))\nErr(Closed)"))
    (expect-handles :connection 0)))
