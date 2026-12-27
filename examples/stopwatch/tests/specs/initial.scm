; A fresh app opens the Stopwatch tab with no laps and neither clock running.
(test "initial"
  (steps
    (expect-text (segmented) "Stopwatch")
    (expect-tab-order (segmented) (button "Reset") (button "Start"))
    (expect-accessibility (window "stopwatch" :enabled #f
                            (scroll-area :enabled #f
                              (radio-group "Clock mode"
                                (radio-button "Stopwatch" :value 1)
                                (radio-button "Timer" :value 0))
                              (static-text :value "0:00.00")
                              (button "Reset")
                              (button "Lap" :enabled #f)
                              (button "Start" :focused #t)
                              (static-text :value "Laps")
                              (static-text :value "Press Lap while the watch runs."))))
    (expect-interval 47 0)
    (expect-disabled (button "Lap") true)
    (expect-visible (text "0:00.00"))
    (expect-dump (window :width 470 :height 292 :title-bar transparent :title "stopwatch"
                   (vstack :views 1
                     (vstack :views 2
                       (vstack :views 2
                         (hstack :views 3
                           (spacer)
                           (segmented :items ("Stopwatch" "Timer") :selected "Stopwatch")
                           (spacer))
                         (vstack :views 5
                           (text "0:00.00" :color adaptive:121733:f4f6ff :font-size 64 :font "IBMPlexMono-Medm")
                           (hstack :views 3
                             (button "Reset")
                             (button "Lap" :enabled #f)
                             (button "Start"))
                           (hstack :views 3
                             (text "Laps" :color adaptive:121733:f4f6ff :text-style headline)
                             (spacer)
                             (text "" :color adaptive:363e62:bcc6e6 :text-style caption1))
                           (overlay :vertical fill
                             (box :fill adaptive:ffffff:05081a :opacity 0.5)
                             (vstack :views 1
                               (text "Press Lap while the watch runs." :color adaptive:363e62:bcc6e6)))
                           (shortcut)))
                       (vstack :views 0)))
                   (backdrop
                     (surface "" :width 470 :height 320 :pacing ambient :ticking #t :shader fallback))
                   (status-item "Stopwatch" :icon "symbol:stopwatch" :items ("Start" "Lap" "Reset" "Show Stopwatch" "Quit Stopwatch"))))
    (choose "Timer")
    (expect-text (segmented) "Timer")
    (expect-tab-order (segmented) (button "1 min") (button "5 min") (button "10 min") (button "25 min")
      (text-field "Minutes") (stepper "Adjust minutes") (text-field "Seconds") (button "Reset") (button "Start"))
    (expect-accessibility (window "stopwatch" :enabled #f
                            (scroll-area :enabled #f
                              (radio-group "Clock mode"
                                (radio-button "Stopwatch" :value 0)
                                (radio-button "Timer" :value 1 :focused #t))
                              (static-text :value "1:00.00")
                              (progress-indicator "Elapsed timer progress" :value 0 :enabled #f)
                              (button "1 min")
                              (button "5 min")
                              (button "10 min")
                              (button "25 min")
                              (static-text :value "Minutes")
                              (text-field "Minutes" :value "1")
                              (incrementor "Adjust minutes" :value 1
                                (button :enabled #f)
                                (button :enabled #f))
                              (static-text :value "Seconds")
                              (text-field "Seconds" :value "00")
                              (button "Reset")
                              (button "Start"))))
    (expect-visible (text "1:00.00"))
    (expect-text (progress) "0/100")
    (expect-dump (window :width 470 :height 330 :title-bar transparent :title "stopwatch"
                   (vstack :views 1
                     (vstack :views 2
                       (vstack :views 2
                         (hstack :views 3
                           (spacer)
                           (segmented :items ("Stopwatch" "Timer") :selected "Timer")
                           (spacer))
                         (vstack :views 6
                           (text "1:00.00" :color adaptive:121733:f4f6ff :font-size 64 :font "IBMPlexMono-Medm")
                           (progress "Elapsed timer progress" 0/100)
                           (hstack :views 4
                             (button "1 min")
                             (button "5 min")
                             (button "10 min")
                             (button "25 min"))
                           (hstack :views 2
                             (vstack :views 2
                               (text "Minutes" :color adaptive:363e62:bcc6e6 :text-style caption1)
                               (hstack :views 2
                                 (text-field "1")
                                 (stepper "Adjust minutes" :value 1 :min 0 :max 999)))
                             (vstack :views 2
                               (text "Seconds" :color adaptive:363e62:bcc6e6 :text-style caption1)
                               (text-field "00")))
                           (hstack :views 2
                             (button "Reset")
                             (button "Start"))
                           (shortcut)))
                       (vstack :views 0)))
                   (backdrop
                     (surface "" :width 470 :height 358 :pacing ambient :ticking #t :shader fallback))
                   (status-item "Stopwatch" :icon "symbol:stopwatch" :items ("Start" "Lap" "Reset" "Show Stopwatch" "Quit Stopwatch"))))))
