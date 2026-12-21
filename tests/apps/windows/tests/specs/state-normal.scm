(test "open normal and report the presentation once"
  (setup (screen-size 960 640) (local-storage "window-start" "normal"))
  (steps
    (expect-visible (text "normal"))
    (expect-dump (window :width 420 :height 260 :title "windows"
                   (vstack :views 1
                     (vstack :views 2
                       (text "normal")
                       (button "Grow")))))
    (set-window-state normal)
    (expect-visible (text "normal"))
    (set-window-state full-screen)
    (expect-visible (text "normal full-screen"))
    (expect-dump (window :width 960 :height 640 :state full-screen :title "windows"
                   (vstack :views 1
                     (vstack :views 2
                       (text "normal full-screen")
                       (button "Grow")))))
    (set-window-state normal)
    (expect-visible (text "normal full-screen normal"))
    (expect-dump (window :width 420 :height 260 :title "windows"
                   (vstack :views 1
                     (vstack :views 2
                       (text "normal full-screen normal")
                       (button "Grow")))))))
