; A job that has waited 10 seconds for the database says so, and what the busy
; job wrote in its transaction goes with it. The wait holds no worker.
(test "still-busy"
  (setup (worker-pool 1))
  (expect-jobs :cancelled 1)
  (steps
    (click (button "Hold a transaction"))
    (advance-time 0)
    (click (button "Visit"))
    (advance-time 10000)
    (advance-time 0)
    (expect-visible (text "Busy for 10 seconds"))
    (click (button "Cancel"))
    (await-work)
    (expect-handles :database 0)
    (click (button "Visit"))
    (await-work)
    (expect-visible (text "[Int(1), Text(\"A visit\")]"))))
