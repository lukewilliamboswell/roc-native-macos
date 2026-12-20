(test "the status bar measures separately and stays visible as the page scrolls"
  (setup (screen-size 800 700))
  (steps
    (expect-absent (status-bar))
    (press "cmd+8")
    (expect-text (within (status-bar) (text "12 of 204")) "12 of 204")
    (expect-accessible (within (status-bar) (button "Sync")) :role button :label "Sync")
    (window-size 350 300)
    (expect-dump (window :width 440 :height 577 :title "Status"
                   (vstack :views 1
                     (vstack :views 3
                       (shortcut)
                       (text "Page")
                       (button "Last item")))
                   (status-bar
                     (hstack :views 4
                       (text "12 of 204" :color secondary-label :text-style footnote)
                       (spacer)
                       (text "Ready" :color secondary-label :text-style footnote)
                       (button "Sync")))))
    (screen-size 600 300)
    (expect-dump (window :width 440 :height 300 :content-height 548 :title "Status"
                   (vstack :views 1
                     (vstack :views 3
                       (shortcut)
                       (text "Page")
                       (button "Last item")))
                   (status-bar
                     (hstack :views 4
                       (text "12 of 204" :color secondary-label :text-style footnote)
                       (spacer)
                       (text "Ready" :color secondary-label :text-style footnote)
                       (button "Sync")))))
    (focus (button "Last item"))
    (expect-visible (button "Last item"))
    (expect-visible (status-bar))
    (expect-tab-order (button "Last item") (within (status-bar) (button "Sync")))
    (press "Tab")
    (expect-focused (within (status-bar) (button "Sync")))
    (press "Space")
    (expect-text (within (status-bar) (text "Synced")) "Synced")
    (expect-focused (within (status-bar) (button "Sync")))
    (press "cmd+8")
    (expect-absent (status-bar))
    (press "cmd+8")
    (expect-text (within (status-bar) (text "Synced")) "Synced")))
