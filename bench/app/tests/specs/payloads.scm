; A job gets a list of records, and another answers with one. Each record costs the
; same to encode and to decode, however many come before it.
(test "payloads"
  (setup
    (local-storage "bench-scenario" "payloads")
    (worker-pool 1)
    (hold-answers)
    (sizes "bench-size" 128 512 2048))
  (steps
    (click (button "Send"))
    (expect-growth linear)
    (await-work)
    (expect-growth linear)
    (expect-visible (text "Sent: all arrived"))
    (click (button "Fetch"))
    (expect-growth constant)
    (await-work)
    (expect-growth linear)
    (expect-visible (text "Fetched: all arrived"))))
