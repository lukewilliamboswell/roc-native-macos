; A job that finds the database busy waits and holds no worker, so another one
; answers. It writes once the busy job is stopped.
(test "busy"
  (setup (worker-pool 2) (live-effects time))
  (expect-jobs :cancelled 1)
  (steps
    (click (button "Write beside a writer"))
    (await-work)
    (expect-visible (text "[Int(2), Text(\"A visit\")]\n[Int(1), Text(\"Holding\")]"))
    (expect-workers :answered 3 :stopped 1 :lost 0)
    (expect-handles :database 0)))
