; A job makes files and the page holds them. Then they all go to another job
; and come back, twice. An app may hold 64 files, and it has the old ones and
; the new ones for a moment.
(test "handles"
  (setup
    (local-storage "bench-scenario" "handles")
    (worker-pool 1)
    (sizes "bench-size" 2 8 32))
  (limits
    (growth 2 :allocated-bytes 1.4 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record")
    (growth 3 :allocated-bytes 1.4 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (expect-visible (text "No files"))
    (click (button "Send"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "Files came 1 times"))
    (expect-visible (text "file-0.txt"))
    (click (button "Send"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "Files came 2 times"))
    (click (button "Send"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "Files came 3 times"))))
