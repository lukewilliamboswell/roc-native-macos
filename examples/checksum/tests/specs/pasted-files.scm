; Files copied in Finder are checked as dropped ones are. The field for the digest has
; the focus when the window opens, and doesn't get their names.
(test "pasted-files"
  (steps
    (expect-focused (text-field "Expected SHA-256"))
    (copy-files "tests/fixtures/Archive.txt" "tests/fixtures/Notes.txt" "tests/fixtures/Map.txt" "tests/fixtures/SHA256SUMS")
    (press "cmd+v")
    (await-work)
    (expect-text (text-field "Expected SHA-256") "")
    (expect-visible (text "3 of 3 match"))
    (expect-visible (text "Comparing file names with SHA256SUMS."))))
