; One job makes many blocks under a memory limit. The check costs the same for
; each, however many are live, and allocates nothing.
(test "memory"
  (setup
    (local-storage "bench-scenario" "memory")
    (worker-pool 1)
    (sizes "bench-size" 1000 10000 100000))
  (steps
    (click (button "Open"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "All made"))
    (expect-workers :answered 1 :lost 0 :peak-mib-at-most 12)))
