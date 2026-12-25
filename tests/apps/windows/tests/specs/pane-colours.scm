(test "a sidebar and an inspector take a colour of the app's own"
  (setup (local-storage "window-start" "pane-colours"))
  (steps
    (screenshot "plain")
    (toggle (checkbox "Paper"))
    (expect-dump (window :width 760 :height 320 :background adaptive:faf3e3:2a2118 :title "Paper"
                   (vstack :views 0
                     (panes
                       (sidebar :background adaptive:f1e7d0:211a13
                         (vstack :views 2
                           (text "Chapters")
                           (text "Notes" :color secondary-label)))
                       (content
                         (vstack :views 1
                           (checkbox "Paper" :checked #t)))
                       (inspector :background adaptive:e9dcc0:33291e
                         (vstack :views 1
                           (text "About")))))
                   (toolbar :style automatic
                     (toggle-sidebar)
                     (sidebar-separator)
                     (flexible-space)
                     (inspector-separator)
                     (toggle-inspector))))
    (screenshot "paper")
    (screenshot "paper-behind" :inactive)
    ; The colour goes with the pane, and comes back with it.
    (click (toolbar-item "Sidebar"))
    (expect-absent (text "Chapters"))
    (click (toolbar-item "Sidebar"))
    (expect-visible (text "Chapters"))
    (toggle (checkbox "Paper"))
    (expect-dump (window :width 760 :height 320 :title "Paper"
                   (vstack :views 0
                     (panes
                       (sidebar
                         (vstack :views 2
                           (text "Chapters")
                           (text "Notes" :color secondary-label)))
                       (content
                         (vstack :views 1
                           (checkbox "Paper" :checked #f)))
                       (inspector
                         (vstack :views 1
                           (text "About")))))
                   (toolbar :style automatic
                     (toggle-sidebar)
                     (sidebar-separator)
                     (flexible-space)
                     (inspector-separator)
                     (toggle-inspector))))))
