; Six jobs without an end are asked for before the short ones, in a pool for two.
; The first two keep their threads. Each of the others has one slice and then gives
; way, so every short job answers once five slices are over, whatever their number.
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
    (advance-time 10 :computing 2)
    (await-work :computing 3)
    (advance-time 10 :computing 3)
    (await-work :computing 4)
    (advance-time 10 :computing 4)
    (await-work :computing 5)
    (advance-time 10 :computing 5)
    (await-work :computing 6)
    (expect-workers :running 6 :started 6 :answered 0 :preempted 3)
    ; The page takes input while the pool is full.
    (click (button "Switch appearance"))
    (expect-growth constant)
    (advance-time 10 :computing 6)
    (await-work :computing 6)
    (expect-growth linear)
    (expect-visible (text "All answered"))
    (expect-workers :running 6 :queued 0 :started 7 :preempted 4)
    ; The two oldest never end, so the other long ones get no second slice.
    (advance-time 1000 :computing 6)
    (await-work :computing 6)
    (expect-workers :running 6 :preempted 4)
    (click (button "Open"))
    (await-work)
    (expect-workers :running 0 :stopped 6 :lost 0)))
