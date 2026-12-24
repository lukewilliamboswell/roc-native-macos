; A held file follows a rename. One changed in place is unreadable, so
; its digest never covers two versions.
(test "held"
  (steps
    (scratch-file "tests/fixtures/hello.txt")
    (files (file-button "Choose Files…") "tests/fixtures/hello.txt")
    (rename-scratch "tests/fixtures/hello.txt" "moved.txt")
    (click (button "Inspect"))
    (await-work)
    (expect-visible (text "86501f780e3b0baedf53a16cae80a0defcffb5ce1bb167c09ebf9c4f2e669c87" 2))
    (expect-visible (text "hello from a fixture"))
    (expect-visible (text "1 with 21 bytes, complete"))
    (click (button "Clear"))
    (files (file-button "Choose Files…") "tests/fixtures/hello.txt")
    (rewrite-scratch "tests/fixtures/hello.txt" "new text")
    (click (button "Inspect"))
    (await-work)
    (expect-visible (text "unavailable (Unreadable)"))
    (expect-visible (text "unreadable (Unreadable)"))
    (expect-visible (text "Unreadable" 2))
    (expect-visible (text "0 with 0 bytes, Unreadable"))
    (expect-visible (text "none (Unavailable)"))))
