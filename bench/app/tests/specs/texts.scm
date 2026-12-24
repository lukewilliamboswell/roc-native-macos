; A text of 1 KiB, 64 KiB and 1 MiB reaches the page in one turn.
(test "texts"
  (setup
    (local-storage "bench-scenario" "copies")
    (sizes "bench-size" 8 512 8192))
  (steps
    (copy-other-text "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcde\n" :times size)
    (mark-metrics)
    (press "cmd+v")
    (expect-growth linear)
    (expect-work (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "Text pasted"))
    (expect-metric-delta turns 1)))
