; Pasting accepts whitespace and upper-case hexadecimal.
(test "paste-match"
  (steps
    (files (file-button "Choose Files…") "tests/fixtures/Guide.txt")
    (await-work)
    (expect-visible (text "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c"))
    (fill (text-field "Expected SHA-256") "DB63D1790F91EE7B4A53C5DDBE554D53 38f089c478f8a0a4432c0d2e03d9e55c")
    (expect-visible (text "Matches"))
    (expect-visible (text "1 of 1 match"))
    (click (button "Clear"))
    (expect-visible (text "0 of 0 match"))))
