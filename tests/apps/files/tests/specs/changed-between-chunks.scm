; A file that changes after one of its chunks has been read gives no more of
; them, and says so once.
(test "changed-between-chunks"
  (setup (worker-pool 1))
  (steps
    (scratch-file "tests/fixtures/chunks.txt")
    (files (file-button "Choose Files…") "tests/fixtures/chunks.txt")
    (click (button "First chunk"))
    (await-work)
    (expect-work (file-read = 1) (file-read-bytes = 65536))
    (expect-visible (text "1 with 65536 bytes, complete"))
    (rewrite-scratch "tests/fixtures/chunks.txt" "new text")
    (click (button "Other chunks"))
    (await-work)
    (expect-work (file-read = 0))
    (expect-visible (text "1 with 65536 bytes, Unreadable"))))
