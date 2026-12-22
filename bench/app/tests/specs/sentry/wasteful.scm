; Sixteen labels, twenty writes apiece, one layout pass after mount.
(test "wasteful"
  (setup
    (local-storage "bench-scenario" "wasteful")
    (local-storage "bench-size" "1"))
  (steps
    (click (button "Toggle"))))
