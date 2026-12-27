; A clean preset closes immediately.
(test "close-clean"
  (setup (audio-clock manual))
  (steps
    (await-work)
    (close-window)
    (expect-exit)))
