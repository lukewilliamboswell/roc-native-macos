(test "open minimized and report the presentation once"
  (setup (screen-size 960 640) (local-storage "window-start" "minimized"))
  (steps
    (expect-visible (text "minimized"))
    (expect-dump (window :width 420 :height 260 :state minimized :title "windows"
                   (vstack :views 1
                     (vstack :views 2
                       (text "minimized")
                       (button "Grow")))))
    (set-window-state minimized)
    (expect-visible (text "minimized"))
    (set-window-state normal)
    (expect-visible (text "minimized normal"))
    (expect-dump (window :width 420 :height 260 :title "windows"
                   (vstack :views 1
                     (vstack :views 2
                       (text "minimized normal")
                       (button "Grow")))))))
