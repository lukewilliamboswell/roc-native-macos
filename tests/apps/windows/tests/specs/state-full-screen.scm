(test "open full-screen and report the presentation once"
  (setup (screen-size 960 640) (local-storage "window-start" "full-screen"))
  (steps
    (expect-visible (text "full-screen"))
    (expect-dump (window :width 960 :height 640 :state full-screen :title "windows"
                   (vstack :views 1
                     (vstack :views 2
                       (text "full-screen")
                       (button "Grow")))))
    (set-window-state full-screen)
    (expect-visible (text "full-screen"))
    (set-window-state normal)
    (expect-visible (text "full-screen normal"))
    (expect-dump (window :width 420 :height 260 :title "windows"
                   (vstack :views 1
                     (vstack :views 2
                       (text "full-screen normal")
                       (button "Grow")))))))
