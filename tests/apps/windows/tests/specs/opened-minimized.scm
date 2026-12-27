; What macOS asks the app to open brings back a window that is in the Dock, so that the
; person sees something. A window that is on the screen stays as it is.
(test "a link brings the window back"
  (setup (screen-size 960 640) (local-storage "window-start" "normal") (open-url "windows-test:1"))
  (steps
    (expect-visible (text "normal windows-test:1"))
    (set-window-state minimized)
    (open-url "windows-test:2")
    (expect-visible (text "normal windows-test:1 minimized normal windows-test:2"))
    (set-window-state zoomed)
    (open-url "windows-test:3")
    (expect-visible (text "normal windows-test:1 minimized normal windows-test:2 zoomed windows-test:3"))))
