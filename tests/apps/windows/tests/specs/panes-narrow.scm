(test "a narrow window hides the sidebar and a wide one brings it back"
  (setup (local-storage "window-start" "panes"))
  (steps
    (type (text-field "Search") "atlas")
    (window-size 500 600)
    (expect-absent (button "Archive"))
    (window-size 900 600)
    (expect-visible (button "Archive"))
    (expect-text (text-field "Search") "atlas")))
