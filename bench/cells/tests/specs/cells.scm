; A write takes a step for each cell that stands before its own in the store's
; record. So it may grow with the place of the cell, and no faster.
(test "cells"
  (setup (sizes "cells-count" 4 16 64))
  (steps
    (expect-visible (text "Written 0 and 0 times"))
    (click (button "Write"))
    ; TODO(generic-record-write)
    (expect-growth linear)
    (expect-visible (text "Written 1 and 0 times"))
    (click (button "Write the first"))
    (expect-growth constant)
    (expect-visible (text "Written 1 and 1 times"))))
