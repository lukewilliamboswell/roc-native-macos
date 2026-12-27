; Clear while two drops wait or are checked. Its four jobs stop, the files close, and nothing of
; them reaches the next drop.
(test "cleared"
  (setup (hold-answers))
  (expect-jobs :cancelled 4)
  (steps
    (drop "tests/fixtures/Guide.txt" :times 500)
    (drop "tests/fixtures/Map.txt" :times 5)
    (click (button "Clear"))
    (await-work)
    (expect-visible (text "No files"))
    (expect-handles :file 0)
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (drop "tests/fixtures/Guide.txt")
    (await-work)
    (expect-visible (text "1 matches"))))
