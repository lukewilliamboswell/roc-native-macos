; A job that has run a program computes past its slice and gives way to an older one.
; Another then runs its own program while both still compute.
(test "slices"
  (setup (worker-pool 1) (live-effects cmd))
  (expect-jobs :cancelled 2)
  (steps
    (require-slices)
    (click (button "Say first, behind an endless job"))
    (await-work :computing 1)
    (advance-time 10 :computing 1)
    ; The second job has run its program, and waits.
    (await-work :computing 1)
    (expect-workers :running 2 :waiting 1)
    (advance-time 10 :computing 1)
    (await-work :computing 2)
    (advance-time 10 :computing 2)
    (await-work :computing 2)
    (expect-workers :running 2 :answered 0 :preempted 1)
    (click (button "Say beside them"))
    (await-work :computing 2)
    (expect-visible (text "In between"))
    (expect-workers :running 2 :answered 1 :preempted 1)
    (expect-handles :process 0)
    (click (button "Cancel"))
    (await-work)
    (expect-workers :running 0 :stopped 2 :lost 0)))
