; Inspect a file for the README screenshot.
(test "preview"
  (steps
    (files (file-button "Choose Files…") "tests/fixtures/hello.txt")
    (click (button "Inspect"))
    (await-work)
    (expect-visible (text "hello from a fixture"))
    (screenshot "readme")))
