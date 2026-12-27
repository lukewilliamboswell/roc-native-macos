(test "FitContent keeps fitting as its contents grow"
  (setup (screen-size 960 640) (local-storage "window-start" "fit"))
  (steps
    (expect-visible (text "normal"))
    (expect-dump (window :width 320 :height 84 :title "windows"
                   (vstack :views 1
                     (vstack :views 2
                       (text "normal")
                       (button "Grow")))))
    (set-window-state zoomed)
    (click (button "Grow"))
    (expect-visible (text "More room"))
    (expect-visible (text "normal"))
    (expect-dump (window :width 320 :height 123 :title "windows"
                   (vstack :views 1
                     (vstack :views 3
                       (text "normal")
                       (button "Grow")
                       (text "More room" :text-style large-title)))))))
