; Each piece waits for an answer to the one before it.
(test "pieces"
  (setup (worker-pool 1) (live-effects tcp))
  (steps
    (click (button "Pieces"))
    (await-work)
    (expect-visible (text "100500 bytes"))
    (expect-work (tcp-receive-bytes = 100500) (tcp-send = 102))))
