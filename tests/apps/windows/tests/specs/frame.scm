(test "opening size, fixed edges, reactive limits and overflow"
  (setup (screen-size 640 480))
  (steps
    (expect-dump (window :width 360 :height 340 :title "Windows" :position (80 36) _ (dock-tile)))
    (window-size 360 260)
    (expect-dump (window :width 360 :height 340 :title "Windows" :position (80 36) _ (dock-tile)))
    (focus (button "Show tall content"))
    (click (button "Show tall content"))
    (expect-focused (button "Show tall content"))
    (expect-dump (window :width 360 :height 340 :content-height _ :title "Windows" :subtitle "Tall content shown" :position (80 36) _ (dock-tile)))
    (click (button "Show tall content"))
    (expect-dump (window :width 360 :height 260 :content-height _ :title "Windows" :subtitle "Tall content shown" :position (80 36) _ (dock-tile)))))
