; A thousand downloads at once. The list draws only the rows in sight, so
; the window answers while they are checked. The drop is one request, and the table
; is written once for each list of digests, so few of them share the thousand.
(test "files-1000"
  (setup (worker-pool 1) (hold-answers))
  (steps
    (mark-metrics)
    (drop "tests/fixtures/Guide.txt" :times 1000)
    (expect-allocations-at-most :dev 1237)
    (expect-allocated-bytes-at-most :dev 2478408)
    (mark-metrics)
    (await-work)
    (expect-metric-delta turns 4)
    (expect-allocations-at-most :dev 2196)
    (expect-allocated-bytes-at-most :dev 2688364)
    (expect-visible (text "0 of 1000 match"))
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (expect-visible (text "1000 of 1000 match"))))
