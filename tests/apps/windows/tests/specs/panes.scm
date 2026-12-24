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
                           (button "Read")))
                       (inspector
                         (vstack :views 1
                           (checkbox "Starred" :checked #f))))
                     (shortcut))
                   (toolbar :style automatic
                     (toggle-sidebar)
                     (sidebar-separator)
                     (flexible-space)
                     (inspector-separator)
                     (toggle-inspector))
                   (status-bar
                     (text "Ready"))))
    ; The window's own shortcut works beside panes.
    (press "cmd+k" :heard true)
    (expect-visible (text "Shortcut heard"))
    (type (text-field "Search") "atlas")
    (press "ctrl+cmd+s")
    (expect-absent (button "Archive"))
    (click (button "Read"))
    (click (toolbar-item "Sidebar"))
    (expect-visible (button "Archive"))
    (expect-text (text-field "Search") "atlas")
    (click (button "Archive"))
    (expect-visible (text "Archive opened"))
    (focus (checkbox "Starred"))
    (click (toolbar-item "Inspector"))
    (expect-absent (checkbox "Starred"))
    (press "ctrl+cmd+i")
    (toggle (checkbox "Starred"))
    (expect-checked (checkbox "Starred") true)))
