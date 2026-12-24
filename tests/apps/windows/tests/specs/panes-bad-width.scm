(test "a saved width that is too large leaves room for the page"
  (setup
    (local-storage "window-start" "panes")
    (local-storage "__roc_sidebar__:library" "shown 99999"))
  (steps
    (expect-visible (button "Archive"))
    (click (button "Read"))
    (expect-visible (text "Page read"))))
