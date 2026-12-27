(test "recover a window from a larger detached display within this screen"
  (setup
    (screen-size 540 380)
    (local-storage "window-start" "remember")
    (local-storage "__roc_window_frame__:main" "1600 1200 780 580 0 0 2400 1800 "))
  (steps
    (expect-dump (window :width 540 :height 380 :title "Remembered" :position (0 0) _))))
