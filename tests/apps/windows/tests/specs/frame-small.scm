(test "opening frame clamps into a small screen"
  (setup (screen-size 340 160))
  (steps
    (expect-dump (window :width 340 :height 160 :title "Windows" :position (0 0) _ (dock-tile)))
    ; No Ui.scroll holds the text, so the page of the window scrolls to it.
    (click (button "Show tall content"))
    (scroll-to (text "End of the content"))
    (expect-visible (text "End of the content"))))
