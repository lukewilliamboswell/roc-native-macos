; How a program ends is an answer. Its errors, variables and folder are as asked.
(test "ends"
  (setup (worker-pool 1) (live-effects cmd))
  (steps
    (click (button "Ends"))
    (await-work)
    (expect-visible (text "Exited(3) \"out\n\" \"err\n\"\nExited(0) \"out\nerr\n\" \"\"\nSignalled(9) \"\" \"\"\nExited(0) \"a b\n/usr\n\" \"\""))))
