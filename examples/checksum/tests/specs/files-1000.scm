; A thousand downloads at once. The list draws only the rows in sight, so
; the window answers while they are checked.
(test "files-1000"
  (setup (worker-pool 1))
  (steps
    (drop "tests/fixtures/Guide.txt" :times 1000)
    (await-work)
    (expect-visible (text "0 of 1000 match"))
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (expect-visible (text "1000 of 1000 match"))))
