(test "grow the saved width to the minimum and trim height to the maximum"
  (setup
    (screen-size 1024 768)
    (local-storage "window-start" "remember")
    (local-storage "__roc_window_frame__:main" "100 1200 220 620 0 0 2400 2000 "))
  (steps
    (expect-dump (window :width 360 :height 510 :title "Remembered" :position (100 0) _))))
