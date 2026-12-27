; A standard command that the window does not have leaves its key to the app.
(test "a fixed window has no full screen, and a sheet does not close"
  (setup (local-storage "window-start" "standard-keys"))
  (steps
    (press "cmd+ctrl+f" :heard true)
    (expect-visible (text "Full-screen key"))
    (click (button "Open"))
    (press "cmd+w" :heard true)
    (expect-absent (sheet))
    (expect-visible (text "Close key"))))
