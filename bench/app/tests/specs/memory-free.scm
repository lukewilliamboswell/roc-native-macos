; The job of `memory.scm` without a limit. Its counts are the same.
(test "memory-free"
  (setup
    (local-storage "bench-scenario" "memory-free")
    (worker-pool 1)
    (sizes "bench-size" 1000 10000 100000))
  (steps
    (click (button "Open"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "All made"))
    (expect-workers :answered 1 :lost 0 :peak-mib-at-most 12)))
