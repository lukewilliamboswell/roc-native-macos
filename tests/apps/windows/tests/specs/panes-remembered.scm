(test "a hidden sidebar stays hidden when the app is opened again"
  (setup (local-storage "window-start" "panes"))
  (steps
    (press "ctrl+cmd+s")
    (expect-absent (button "Archive"))
    (reload)
    (expect-absent (button "Archive"))
    (press "ctrl+cmd+s")
    (expect-visible (button "Archive"))))
