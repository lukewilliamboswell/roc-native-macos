; Clear while the digests of two drops are on their way. Both
; requests end, the files of both close, and no late digest reaches the next drop.
(test "cleared"
  (setup (hold-answers))
  (steps
    (drop "tests/fixtures/Guide.txt" :times 20)
    (drop "tests/fixtures/Map.txt" :times 5)
    (expect-visible (text "0 of 25 match"))
    (expect-pending-effects 2)
    (click (button "Clear"))
    (expect-visible (text "0 of 0 match"))
    (expect-pending-effects 0)
    (await-work)
    (expect-handles :file 0)
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (drop "tests/fixtures/Guide.txt")
    (await-work)
    (expect-visible (text "1 of 1 match"))))
