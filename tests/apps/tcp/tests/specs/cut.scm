; The server resets after its last bytes, and macOS says so before the job reads them.
(test "cut"
  (setup (worker-pool 1) (live-effects tcp))
  (steps
    (click (button "Cut"))
    (await-work)
    (expect-visible (text "1000 bytes, then Reset"))))
