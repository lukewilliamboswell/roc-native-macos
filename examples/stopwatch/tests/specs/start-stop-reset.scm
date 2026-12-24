; Record three laps and check both labels and newest-first order.
(test "start-stop-reset"
  (setup (initial-time 1700000000000))
  (steps
    (click (button "Start"))
    (advance-time 0)
    (expect-interval 47 1)
    (advance-time 1250)
    (tick-interval 47)
    (expect-visible (text "0:01.25"))
    (click (button "Lap"))
    (advance-time 500)
    (mark-metrics)
    (tick-interval 47)
    (expect-metric-delta set_text 1)
    ; Measured with both clocks mounted, native initial focus, and the packaged face.
    ; TODO(slow-lambda-sets)
    (expect-allocations-at-most :dev 48)
    (expect-allocated-bytes-at-most :dev 9932)
    (click (button "Lap"))
    (advance-time 750)
    (tick-interval 47)
    (click (button "Lap"))
    (click (button "Stop"))
    (expect-interval 47 0)
    (expect-visible (text "Fastest"))
    (expect-visible (text "Slowest"))
    (expect-visible (text "Lap 3"))
    (screenshot "readme")
    (expect-dump (window :width 470 :height 375 :title "stopwatch"
                   (vstack :views 1
                     (vstack :views 2
                       (vstack :views 2
                         (hstack :views 3
                           (spacer)
                           (segmented :items ("Stopwatch" "Timer") :selected "Stopwatch")
                           (spacer))
                         (vstack :views 5
                           (box
                             (text "0:02.50" :font-size 60 :font "IBMPlexMono-Medm"))
                           (hstack :views 3
                             (button "Reset")
                             (button "Lap" :enabled #f)
                             (button "Start"))
                           (hstack :views 3
                             (text "Laps" :text-style headline)
                             (spacer)
                             (text "3 recorded" :color secondary-label :text-style caption1))
                           (box :border line:1:separator
                             (vstack :views 4
                               (hstack :views 4
                                 (text "Lap" :color secondary-label :text-style caption1)
                                 (text "Split" :color secondary-label :text-style caption1)
                                 (spacer)
                                 (text "Total" :color secondary-label :text-style caption1))
                               (hstack :views 5
                                 (text "Lap 3" :color secondary-label)
                                 (text "0:00.75" :font "IBMPlexMono-Medm")
                                 (text "" :color secondary-label :text-style caption1)
                                 (spacer)
                                 (text "0:02.50" :color secondary-label :font "IBMPlexMono-Medm"))
                               (hstack :views 5
                                 (text "Lap 2" :color secondary-label)
                                 (text "0:00.50" :font "IBMPlexMono-Medm")
                                 (text "Fastest" :color secondary-label :text-style caption1)
                                 (spacer)
                                 (text "0:01.75" :color secondary-label :font "IBMPlexMono-Medm"))
                               (hstack :views 5
                                 (text "Lap 1" :color secondary-label)
                                 (text "0:01.25" :font "IBMPlexMono-Medm")
                                 (text "Slowest" :color secondary-label :text-style caption1)
                                 (spacer)
                                 (text "0:01.25" :color secondary-label :font "IBMPlexMono-Medm"))))
                           (shortcut)))
                       (vstack :views 0)))
                   (status-item "Stopwatch" :icon "symbol:stopwatch" :title "0:02" :items ("Start" "Lap" "Reset" "Show Stopwatch" "Quit Stopwatch"))))
    (click (button "Reset"))
    (expect-visible (text "0:00.00"))
    (expect-absent (text "Lap 1"))
    (expect-dump (window :width 470 :height 309 :title "stopwatch"
                   (vstack :views 1
                     (vstack :views 2
                       (vstack :views 2
                         (hstack :views 3
                           (spacer)
                           (segmented :items ("Stopwatch" "Timer") :selected "Stopwatch")
                           (spacer))
                         (vstack :views 5
                           (box
                             (text "0:00.00" :font-size 60 :font "IBMPlexMono-Medm"))
                           (hstack :views 3
                             (button "Reset")
                             (button "Lap" :enabled #f)
                             (button "Start"))
                           (hstack :views 3
                             (text "Laps" :text-style headline)
                             (spacer)
                             (text "" :color secondary-label :text-style caption1))
                           (box :border line:1:separator
                             (vstack :views 1
                               (text "Press Lap while the watch runs." :color secondary-label)))
                           (shortcut)))
                       (vstack :views 0)))
                   (status-item "Stopwatch" :icon "symbol:stopwatch" :items ("Start" "Lap" "Reset" "Show Stopwatch" "Quit Stopwatch"))))))
