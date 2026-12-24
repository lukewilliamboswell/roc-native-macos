; A remembered file is the person's own, opened again after a reload under its own name. It has
; nothing to do with a file stored under the same key.
(test "remember"
  (steps
    (files "tests/fixtures/one.txt")
    (fill (text-field "Key") "song")
    (click (button "Remember"))
    (await-work)
    (expect-visible (text "Remembered"))
    (expect-no-stored-file "song")
    (reload)
    (fill (text-field "Key") "song")
    (click (button "Reopen"))
    (await-work)
    (expect-visible (text "Opened one.txt (text/plain), 18 bytes"))
    (click (button "Forget"))
    (await-work)
    (expect-visible (text "Forgotten"))
    (click (button "Reopen"))
    (await-work)
    (expect-visible (text "Missing"))
    ; The person has no such file.
    (fill (text-field "Key") "data/note.txt")
    (click (button "Open asset"))
    (await-work)
    (click (button "Remember"))
    (await-work)
    (expect-visible (text "NotSaved"))))
