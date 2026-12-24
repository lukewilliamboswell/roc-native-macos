; Each digest has a button that copies it, and nothing else.
(test "copy-digest"
  (steps
    (files (file-button "Choose Files…") "tests/fixtures/Guide.txt")
    (await-work)
    (click (button "Copy SHA-256 of Guide.txt"))
    (await-work)
    (expect-clipboard "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (expect-clipboard-types text)
    (expect-visible (text "Copied the SHA-256 of Guide.txt."))
    (clipboard-busy)
    (click (button "Copy SHA-256 of Guide.txt"))
    (await-work)
    (expect-visible (text "The SHA-256 of Guide.txt could not be copied. Try again."))))
