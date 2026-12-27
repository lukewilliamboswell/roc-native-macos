; Building a table with one insert a row must not copy it for each row. The
; sizes leave out the smallest tables, whose storage grows in large steps.
(test "inserts"
  (setup
    (local-storage "bench-scenario" "inserts")
    (sizes "bench-size" 512 2048 8192))
  (steps
    (expect-visible (text "0 rows"))
    (click (button "Insert all"))
    (expect-growth linear)
    (expect-absent (text "0 rows"))))
