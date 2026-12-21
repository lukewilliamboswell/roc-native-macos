(test "restore the user frame before fitting content on reload"
  (setup (screen-size 960 720) (local-storage "window-start" "remember"))
  (steps
    (expect-dump (window :width 360 :height 220 :title "Remembered" :position (20 32) _))
    (window-size 580 410)
    (move-window 120 90)
    (expect-dump (window :width 580 :height 410 :title "Remembered" :position (120 90) _))
    (reload)
    (expect-dump (window :width 580 :height 410 :title "Remembered" :position (120 90) _))
    (move-window -16 100)
    (reload)
    (expect-dump (window :width 580 :height 410 :title "Remembered" :position (0 100) _))))
