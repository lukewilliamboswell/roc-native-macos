; Reset puts the count back to 0, whatever it was.
(test "reset"
  (steps
    (click (button "Increase"))
    (click (button "Increase"))
    (expect-visible (text "2"))
    (click (button "Reset"))
    (expect-visible (text "0"))
    (screenshot "readme")
    (expect-dump (window :width 360 :height 261
                   (vstack :views 1
                     (vstack :views 6
                       (text "Counter" :color secondary-label :text-style headline)
                       (box :border line:1:separator
                         (status-text "0" :design monospaced-digits :font-size 72 :weight medium))
                       (hstack :views 3
                         (tooltip "Decrease count"
                           (button "Decrease" :enabled #f))
                         (button "Reset")
                         (tooltip "Increase count"
                           (button "Increase")))
                       (shortcut)
                       (shortcut)
                       (shortcut)))))))
