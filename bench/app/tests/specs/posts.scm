; Posts of one turn that wait for a slot. Each answer frees one, and the first
; that waits is sent then. The others are not touched.
(test "posts"
  (setup
    (local-storage "bench-scenario" "posts")
    (hold-answers)
    (sizes "bench-size" 64 256 1024))
  (steps
    (expect-pending-effects 4095)
    (mark-metrics)
    (click (button "Post"))
    (expect-growth linear)
    (expect-pending-effects 4096)
    (expect-visible (text "Not all answered"))
    (await-work)
    (expect-growth linear)
    (expect-waiting-effects 0)
    (expect-pending-effects 4095)
    (expect-visible (text "All answered"))))
