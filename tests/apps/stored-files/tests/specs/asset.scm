; The page and a worker job open a file of assets/ by its path there. Opening it
; reads none of it, and another app never gets it.
(test "asset"
  (steps
    (fill (text-field "Key") "data/note.txt")
    (mark-metrics)
    (click (button "Open asset"))
    (await-work)
    (expect-visible (text "Opened note.txt (text/plain), 21 bytes"))
    (expect-work (file-open = 1) (file-read = 0))
    (click (button "Copy"))
    (await-work)
    (expect-visible (text "NotSaved"))
    (click (button "Last of 300"))
    (await-work)
    (expect-visible (text "1 copied, the last 28 bytes"))
    (click (button "Open asset in job"))
    (await-work)
    (expect-visible (text "Job opened note.txt (text/plain): shipped with the app\n"))))
