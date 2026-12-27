(test "a narrow window opens again as narrow, and still has its sidebar"
  (setup (screen-size 1200 800) (local-storage "window-start" "panes"))
  (steps
    (window-size 500 600)
    (expect-absent (button "Archive"))
    (reload)
    (expect-dump (window :width 500 :height 600 :title "Library" _ _ _))
    (expect-absent (button "Archive"))
    (window-size 900 600)
    (expect-visible (button "Archive"))))
