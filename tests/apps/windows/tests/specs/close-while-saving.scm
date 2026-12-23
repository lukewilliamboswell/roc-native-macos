; A window that closes does not take its own save with it. The first window's
; answer reaches the other one, and the app ends after the last window's save.
(test "Close each window while it saves"
  (setup (local-storage "window-start" "saves") (hold-answers))
  (steps
    (click (within (window "First") (button "Save")))
    (close-window (window "First"))
    (expect-absent (window "First"))
    (await-work)
    (expect-visible (text "Saved: 1"))
    (hold-answers)
    (click (button "Save"))
    (close-window (window "Second"))
    (await-work)
    (expect-exit)))
