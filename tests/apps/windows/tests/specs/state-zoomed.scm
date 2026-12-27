(test "open zoomed and report the presentation once"
  (setup (screen-size 960 640) (local-storage "window-start" "zoomed"))
  (steps
    (expect-visible (text "zoomed"))
    (expect-dump (window :width 960 :height 640 :state zoomed :title "windows"
                   (vstack :views 1
                     (vstack :views 2
                       (text "zoomed")
                       (button "Grow")))))
    (set-window-state zoomed)
    (expect-visible (text "zoomed"))
    (click (button "Grow"))
    (expect-visible (text "More room"))
    (expect-dump (window :width 960 :height 640 :state zoomed :title "windows"
                   (vstack :views 1
                     (vstack :views 3
                       (text "zoomed")
                       (button "Grow")
                       (text "More room" :text-style large-title)))))
    (set-window-state normal)
    (expect-visible (text "zoomed normal"))
    (expect-dump (window :width 420 :height 260 :title "windows"
                   (vstack :views 1
                     (vstack :views 3
                       (text "zoomed normal")
                       (button "Grow")
                       (text "More room" :text-style large-title)))))))
