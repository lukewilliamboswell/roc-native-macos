; Two series share the bars of a category, with zero as their foot. VoiceOver reads a name and a
; value for each bar.
(test "charts"
  (steps
    (window-size 640 340)
    (expect-dump (window :width 640 :height 340
                   (vstack :views 1
                     (vstack :views 3
                       (segmented :items ("Two years" "Nothing" "Many" "Refused") :selected "Two years")
                       (text "Ok(\"a chart\")")
                       (surface "Balance" :width 600 :height 220 :pacing on-demand :regions 8
                         (space :points)
                         (stroke separator 1.0 36.0,200.5 596.0,200.5)
                         (stroke tertiary-label 1.0 36.0,157.5 596.0,157.5)
                         (stroke separator 1.0 36.0,114.5 596.0,114.5)
                         (stroke separator 1.0 36.0,71.5 596.0,71.5)
                         (stroke separator 1.0 36.0,28.5 596.0,28.5)
                         (fill blue 81.0,157.0 81.0,109.4 85.0,105.4 101.0,105.4 105.0,109.4 105.0,157.0 close)
                         (fill orange 107.0,157.0 107.0,96.5 111.0,92.5 127.0,92.5 131.0,96.5 131.0,157.0 close)
                         (fill blue 221.0,157.0 221.0,172.6 225.0,176.6 241.0,176.6 245.0,172.6 245.0,157.0 close)
                         (fill orange 247.0,157.0 247.0,148.1 251.0,144.1 267.0,144.1 271.0,148.1 271.0,157.0 close)
                         (fill blue 361.0,157.0 361.0,126.6 365.0,122.6 381.0,122.6 385.0,126.6 385.0,157.0 close)
                         (fill orange 387.0,157.0 387.0,161.6 391.0,165.6 407.0,165.6 411.0,161.6 411.0,157.0 close)
                         (fill blue 501.0,157.0 525.0,157.0 525.0,157.0 501.0,157.0 close)
                         (fill orange 527.0,157.0 527.0,70.7 531.0,66.7 547.0,66.7 551.0,70.7 551.0,157.0 close)
                         (text "-100" secondary-label 11.0 30.0,200.0 :anchor right :design monospaced-digits :max-width 30.0)
                         (text "0" secondary-label 11.0 30.0,157.0 :anchor right :design monospaced-digits :max-width 30.0)
                         (text "100" secondary-label 11.0 30.0,114.0 :anchor right :design monospaced-digits :max-width 30.0)
                         (text "200" secondary-label 11.0 30.0,71.0 :anchor right :design monospaced-digits :max-width 30.0)
                         (text "300" secondary-label 11.0 30.0,28.0 :anchor right :design monospaced-digits :max-width 30.0)
                         (text "First quarter" secondary-label 11.0 106.0,204.0 :anchor top :max-width 134.0)
                         (text "Second quarter" secondary-label 11.0 246.0,204.0 :anchor top :max-width 134.0)
                         (text "Third quarter" secondary-label 11.0 386.0,204.0 :anchor top :max-width 134.0)
                         (text "Fourth quarter" secondary-label 11.0 526.0,204.0 :anchor top :max-width 134.0)
                         (fill blue 36.0,5.0 46.0,5.0 46.0,15.0 36.0,15.0 close)
                         (text "2025" secondary-label 11.0 51.0,10.0 :anchor left :max-width 39.0)
                         (fill orange 96.0,5.0 106.0,5.0 106.0,15.0 96.0,15.0 close)
                         (text "2026" secondary-label 11.0 111.0,10.0 :anchor left :max-width 39.0))))))
    (expect-accessibility (window "charts" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (radio-group "Data"
                                (radio-button "Two years" :value 1)
                                (radio-button "Nothing" :value 0)
                                (radio-button "Many" :value 0)
                                (radio-button "Refused" :value 0))
                              (static-text :value "Ok(\"a chart\")")
                              (group "Balance" :enabled #f
                                (image "First quarter, 2025" :value "120")
                                (image "First quarter, 2026" :value "150")
                                (image "Second quarter, 2025" :value "-45.5")
                                (image "Second quarter, 2026" :value "30")
                                (image "Third quarter, 2025" :value "80")
                                (image "Third quarter, 2026" :value "-20")
                                (image "Fourth quarter, 2025" :value "0")
                                (image "Fourth quarter, 2026" :value "210")))))
    (choose (segmented "Data") "Nothing")
    (expect-dump (window :width 640 :height 322
                   (vstack :views 1
                     (vstack :views 3
                       (segmented :items ("Two years" "Nothing" "Many" "Refused") :selected "Nothing")
                       (text "Ok(\"a chart\")")
                       (surface "Nothing" :width 600 :height 220 :pacing on-demand
                         (space :points)
                         (stroke tertiary-label 1.0 29.0,212.5 596.0,212.5)
                         (stroke separator 1.0 29.0,171.5 596.0,171.5)
                         (stroke separator 1.0 29.0,130.5 596.0,130.5)
                         (stroke separator 1.0 29.0,89.5 596.0,89.5)
                         (stroke separator 1.0 29.0,48.5 596.0,48.5)
                         (stroke separator 1.0 29.0,8.5 596.0,8.5)
                         (text "0.0" secondary-label 11.0 23.0,212.0 :anchor right :design monospaced-digits :max-width 23.0)
                         (text "0.2" secondary-label 11.0 23.0,171.2 :anchor right :design monospaced-digits :max-width 23.0)
                         (text "0.4" secondary-label 11.0 23.0,130.4 :anchor right :design monospaced-digits :max-width 23.0)
                         (text "0.6" secondary-label 11.0 23.0,89.6 :anchor right :design monospaced-digits :max-width 23.0)
                         (text "0.8" secondary-label 11.0 23.0,48.8 :anchor right :design monospaced-digits :max-width 23.0)
                         (text "1.0" secondary-label 11.0 23.0,8.0 :anchor right :design monospaced-digits :max-width 23.0))))))
    (choose (segmented "Data") "Refused")
    (expect-visible (text "Err(WrongCount({ categories: 2, series: \"Visits\", values: 1 }))"))
    (choose (segmented "Data") "Many")
    (expect-work (mark-draw >= 1024))
    (expect-accessible (surface "Days") :role group :label "Days")))
