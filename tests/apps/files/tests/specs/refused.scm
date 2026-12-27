; The app hears of everything it was given and did not get. A folder
; dropped alone is one refusal, and one among files is counted with them.
(test "refused"
  (steps
    (drop "tests/fixtures")
    (expect-visible (text "No files yet (1 refused)"))
    (drop "tests/fixtures/hello.txt" "tests/fixtures" "tests/fixtures/none.txt")
    (expect-visible (text "1 file (3 refused)"))))
