; A file that was empty when it was opened, and was filled since, is unreadable.
; It never passes for an empty one.
(test "filled"
  (steps
    (scratch-file "tests/fixtures/empty.txt")
    (files (file-button "Choose Files…") "tests/fixtures/empty.txt")
    (rewrite-scratch "tests/fixtures/empty.txt" "new text")
    (click (button "Inspect"))
    (await-work)
    (expect-visible (text "unavailable (Unreadable)"))
    (expect-visible (text "unreadable (Unreadable)"))
    (expect-visible (text "Unreadable" 2))
    (expect-visible (text "0 with 0 bytes, Unreadable"))))
