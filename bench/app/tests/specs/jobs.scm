; Every job is asked, waits and answers.
(test "jobs"
  (setup
    (local-storage "bench-scenario" "jobs")
    (worker-pool 8)
    (sizes "bench-size" 8 32 128))
  (limits
    (growth 3 :allocated-bytes 1.7 :fix "plans/workers/18-gather-answers-in-proportion.md"))
  (steps
    (expect-growth linear)
    (expect-visible (text "None asked"))
    (hold-worker-replies)
    (click (button "Open"))
    (expect-growth linear)
    (expect-absent (text "All answered"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "All answered"))))
