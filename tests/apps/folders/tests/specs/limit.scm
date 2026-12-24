; The page and its jobs hold 256 folders together, and a job lets its own go
; when it drops them and when it ends.
(test "limit"
  (steps
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/release")
    (click (button "Hold"))
    (await-work)
    (expect-visible (text "255 held, then TooManyHandles, then opened again"))
    (click (button "List"))
    (await-work)
    (expect-visible (text "Listed"))))
