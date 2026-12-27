; A release shows its day in the user's time zone. In Sydney the first came out a day later
; than in UTC, the second did not in winter time, and the third did in the summer time of 2015.
(test "local-day"
  (setup (initial-time 1796083200000) (initial-time-zone "Australia/Sydney") (initial-region "de-DE"))
  (steps
    (click (button "Load"))
    (stub-http "page" :status 200 :body "[{\"id\":1,\"tag_name\":\"v3\",\"published_at\":\"2026-11-25T22:04:29Z\"},{\"id\":2,\"tag_name\":\"v2\",\"published_at\":\"2026-06-30T13:30:00Z\"},{\"id\":3,\"tag_name\":\"v1\",\"published_at\":\"2015-01-01T13:30:00Z\"}]")
    (run-effect 1)
    (await-work)
    (expect-visible (text "30.06.2026"))
    (expect-visible (text "02.01.2015"))
    (click (button "v2"))
    (expect-visible (text "26.11.2026"))))
