; An echo of the server of the checks.
(test "ask"
  (setup (worker-pool 1) (live-effects tcp))
  (steps
    (click (button "Ask"))
    (await-work)
    (expect-visible (text "How are you?"))
    (expect-work (tcp-send = 1) (tcp-send-bytes = 18))
    (expect-handles :connection 0)))
