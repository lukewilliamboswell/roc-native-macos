; A list with a picture from a file in each row. Only the rows in sight read theirs, however
; many files the page holds.
(test "file-images"
  (setup
    (local-storage "bench-scenario" "file-images")
    (sizes "bench-size" 64 256 1024))
  (steps
    (expect-growth linear)
    (click (button "Build"))
    (await-work)
    (mark-metrics)
    ; A row has 4 views and 23 rows come. They are gone over once more when AppKit draws
    ; before the pictures are there.
    (scroll (list 1) 40)
    (expect-growth constant (constraint-pass <= 190))
    (expect-work (picture-decode >= 1) (picture-decode <= 40))
    (scroll (list 1) 0)
    ; These are there from before, except one that only touched the edge.
    (expect-work (picture-decode <= 1))
    (expect-growth constant)))
