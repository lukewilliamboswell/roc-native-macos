; Each click is one engine turn: three up and one down leave 2.
(test "increment"
  (steps
    (expect-visible (text "0"))
    (click (button "Increase"))
    (click (button "Increase"))
    (click (button "Increase"))
    (click (button "Decrease"))
    (expect-visible (text "2"))
    (expect-absent (text "0"))
    (expect-accessibility (window _ :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (static-text :value "Counter")
                              (static-text :value "2")
                              (button "Decrease" :help "Decrease count")
                              (button "Reset")
                              (button "Increase" :help "Increase count"))))
    (expect-dump (window :width 360 :height 261
                   (vstack :views 1
                     (vstack :views 6
                       (text "Counter" :color secondary-label :text-style headline)
                       (box :border line:1:separator
                         (status-text "2" :design monospaced-digits :font-size 72 :weight medium))
                       (hstack :views 3
                         (tooltip "Decrease count"
                           (button "Decrease"))
                         (button "Reset")
                         (tooltip "Increase count"
                           (button "Increase")))
                       (shortcut)
                       (shortcut)
                       (shortcut)))))))
