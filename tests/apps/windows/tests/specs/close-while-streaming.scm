; The same for jobs that send updates. The job waits for the page to read, and what
; is left of the page reads on.
(test "Close each window while its stream saves"
  (setup (local-storage "window-start" "saves") (hold-answers))
  (steps
    (click (within (window "First") (button "Save Each")))
    (close-window (window "First"))
    (expect-absent (window "First"))
    (await-work)
    (expect-visible (text "Saved: 1000, all"))
    (hold-answers)
    (click (button "Save Each"))
    (close-window (window "Second"))
    (await-work)
    (expect-exit)))
