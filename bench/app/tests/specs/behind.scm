; Six jobs of one task without an end are asked for before the short ones, in a pool for
; two. Two of them begin and keep their threads. The other four wait for those, and every
; short job passes them once a slice is over, whatever their number.
(test "behind"
  (setup
    (local-storage "bench-scenario" "behind")
    (worker-pool 2)
    (sizes "bench-size" 8 32 128))
  (expect-jobs :cancelled 6)
  (steps
    (require-slices)
    (click (button "Open"))
    (expect-growth linear)
    (await-work :computing 2)
    (expect-workers :running 2 :started 2 :answered 0)
    ; The page takes input while the pool is full.
    (click (button "Switch appearance"))
    (expect-growth constant)
    (advance-time 10 :computing 2)
    (await-work :computing 2)
    (expect-growth linear)
    (expect-visible (text "All answered"))
    (expect-workers :running 2 :queued 4 :started 3 :preempted 0)
    (advance-time 1000 :computing 2)
    (await-work :computing 2)
    (expect-workers :running 2 :queued 4 :preempted 0)
    (click (button "Open"))
    (await-work)
    (expect-workers :running 0 :queued 0 :stopped 2 :lost 0)))
