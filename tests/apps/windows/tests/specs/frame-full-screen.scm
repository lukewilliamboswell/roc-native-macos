(test "leave full screen at the saved normal size and position"
  (setup
    (screen-size 960 720)
    (local-storage "window-start" "remember-full")
    (local-storage "__roc_window_frame__:main" "100 1200 580 620 0 0 2400 2000 "))
  (steps
    (expect-dump (window :width 960 :height 720 :state full-screen :title "Remembered" :position (0 0) _))
    (set-window-state normal)
    (expect-dump (window :width 580 :height 510 :title "Remembered" :position (100 0) _))))
