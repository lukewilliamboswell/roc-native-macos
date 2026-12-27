; A popover in AppKit's look, and one in a colour of the app's own.
(test "a popover in a colour"
  (setup (local-storage "gallery-page" "popover-background"))
  (steps
    (click (button "Open usual"))
    (click (button "Open green"))
    (expect-accessible (popover "green") :role popover :label "green")
    (screenshot "popover-background")
    (expect-dump (window :width 460 :height 300
                   (vstack :views 1
                     (vstack :views 3
                       (popover :presentation presented
                         (button "Open usual")
                         (vstack :views 3
                           (text "The usual popover")
                           (text "Oval leaves" :color secondary-label)
                           (button "Close usual")))
                       (spacer)
                       (popover :presentation presented :background adaptive:dcebd2:24351f
                         (button "Open green")
                         (vstack :views 3
                           (text "The green popover")
                           (text "Oval leaves" :color secondary-label)
                           (button "Close green")))))))
    (dismiss (popover "green"))
    (expect-absent (popover "green"))))
