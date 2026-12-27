; A job holds the files it was sent, the ones it writes and an open
; builder, and can still answer with all 64 files an answer may carry. One
; more is refused by name and costs nothing else. Files that the job drops
; make room for others, so it can write any number in turn.
(test "job-files"
  (steps
    (files "tests/fixtures/one.txt")
    (click (button "65 copies"))
    (await-work)
    (expect-visible (text "TooManyFiles"))
    (click (button "64 copies"))
    (await-work)
    (expect-visible (text "64 copied, the last 25 bytes"))
    (click (button "Copy the copies"))
    (await-work)
    (expect-visible (text "64 copied, the last 32 bytes"))
    (click (button "Last of 300"))
    (await-work)
    (expect-visible (text "1 copied, the last 25 bytes"))
    (expect-workers :lost 0)))
