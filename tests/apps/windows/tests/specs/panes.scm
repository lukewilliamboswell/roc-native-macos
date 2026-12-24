(test "a sidebar goes and comes back beside the page"
  (setup (local-storage "window-start" "panes"))
  (steps
    (expect-dump (window :width 900 :height 600 :title "Library"
                   (vstack :views 0
                     (panes
                       (sidebar
                         (vstack :views 2
                           (text-field "None")
                           (button "Archive")))
                       (content
                         (vstack :views 1
                           (button "Read")))))
                   (status-bar
                     (text "Ready"))))
    (type (text-field "Search") "atlas")
    (press "ctrl+cmd+s")
    (expect-absent (button "Archive"))
    (click (button "Read"))
    (press "ctrl+cmd+s")
    (expect-visible (button "Archive"))
    (expect-text (text-field "Search") "atlas")
    (click (button "Archive"))
    (expect-visible (text "Archive opened"))))
