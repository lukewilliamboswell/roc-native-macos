; A job answers with handles and the page holds them. Then they all go to
; another job and come back, twice. A message carries at most 64, and
; each takes about 40 bytes of a command.
(test "handles"
  (setup
    (local-storage "bench-scenario" "handles")
    (worker-pool 1)
    (sizes "bench-size" 1 8 64))
  (limits
    (growth 1 :job-allocated-bytes 1.6 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record")
    (growth 2 :allocated-bytes 1.5 :job-allocated-bytes 1.5 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record")
    (growth 3 :allocated-bytes 1.5 :job-allocated-bytes 1.5 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (expect-visible (text "No files"))
    (click (button "Send"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "Files came 1 times"))
    (expect-visible (text "file.txt"))
    (mark-metrics)
    (click (button "Send"))
    (await-work)
    (expect-growth linear)
    (expect-allocated-bytes-at-most :dev 1350861)
    (expect-work (command-bytes <= 2700))
    (expect-visible (text "Files came 2 times"))
    (mark-metrics)
    (click (button "Send"))
    (await-work)
    (expect-growth linear)
    (expect-allocated-bytes-at-most :dev 1354271)
    (expect-work (command-bytes <= 2700))
    (expect-visible (text "Files came 3 times"))))
