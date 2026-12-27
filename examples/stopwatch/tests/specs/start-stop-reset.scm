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
    (expect-allocations-at-most :dev 74)
    (expect-allocated-bytes-at-most :dev 12791)
    (click (button "Lap"))
    (advance-time 750)
    (tick-interval 47)
    (click (button "Lap"))
    (click (button "Stop"))
    (expect-interval 47 0)
    (expect-visible (text "Fastest"))
    (expect-visible (text "Slowest"))
    (expect-visible (text "Lap 3"))
    (renderer metal)
    (frame 16)
    (screenshot "readme")
    (expect-dump (window :width 470 :height 522 :title-bar transparent :title "stopwatch"
                   (vstack :views 1
                     (vstack :views 2
                       (vstack :views 2
                         (hstack :views 3
                           (spacer)
                           (segmented :items ("Stopwatch" "Timer") :selected "Stopwatch")
                           (spacer))
                         (vstack :views 6
                           (text "0:02.50" :color adaptive:121733:f4f6ff :font-size 64 :font "IBMPlexMono-Medm")
                           (hstack :views 3
                             (button "Reset")
                             (button "Lap" :enabled #f)
                             (button "Start"))
                           (hstack :views 3
                             (text "Laps" :color adaptive:121733:f4f6ff :text-style headline)
                             (spacer)
                             (text "3 recorded" :color adaptive:363e62:bcc6e6 :text-style caption1))
                           (overlay :vertical fill
                             (surface "Splits of the latest laps" :width 430 :height 150 :pacing on-demand :regions 3
                               (space :points)
                               (stroke tertiary-label 1.0 57.0,130.5 426.0,130.5)
                               (stroke separator 1.0 57.0,89.5 426.0,89.5)
                               (stroke separator 1.0 57.0,48.5 426.0,48.5)
                               (stroke separator 1.0 57.0,8.5 426.0,8.5)
                               (fill orange 106.5,130.0 106.5,32.3 110.5,28.3 126.5,28.3 130.5,32.3 130.5,130.0 close)
                               (fill green 229.5,130.0 229.5,93.3 233.5,89.3 249.5,89.3 253.5,93.3 253.5,130.0 close)
                               (fill blue 352.5,130.0 352.5,73.0 356.5,69.0 372.5,69.0 376.5,73.0 376.5,130.0 close)
                               (text "0:00.00" adaptive:363e62:bcc6e6 11.0 51.0,130.0 :anchor right :design monospaced-digits :max-width 51.0)
                               (text "0:00.50" adaptive:363e62:bcc6e6 11.0 51.0,89.3 :anchor right :design monospaced-digits :max-width 51.0)
                               (text "0:01.00" adaptive:363e62:bcc6e6 11.0 51.0,48.7 :anchor right :design monospaced-digits :max-width 51.0)
                               (text "0:01.50" adaptive:363e62:bcc6e6 11.0 51.0,8.0 :anchor right :design monospaced-digits :max-width 51.0)
                               (text "Lap 1" adaptive:363e62:bcc6e6 11.0 118.5,134.0 :anchor top :max-width 117.0)
                               (text "Lap 2" adaptive:363e62:bcc6e6 11.0 241.5,134.0 :anchor top :max-width 117.0)
                               (text "Lap 3" adaptive:363e62:bcc6e6 11.0 364.5,134.0 :anchor top :max-width 117.0)))
                           (overlay :vertical fill
                             (box :fill adaptive:ffffff:05081a :opacity 0.5)
                             (vstack :views 4
                               (hstack :views 4
                                 (text "Lap" :color adaptive:363e62:bcc6e6 :text-style caption1)
                                 (text "Split" :color adaptive:363e62:bcc6e6 :text-style caption1)
                                 (spacer)
                                 (text "Total" :color adaptive:363e62:bcc6e6 :text-style caption1))
                               (hstack :views 5
                                 (text "Lap 3" :color adaptive:363e62:bcc6e6)
                                 (text "0:00.75" :color adaptive:121733:f4f6ff :font "IBMPlexMono-Medm")
                                 (text "" :color adaptive:363e62:bcc6e6 :text-style caption1)
                                 (spacer)
                                 (text "0:02.50" :color adaptive:363e62:bcc6e6 :font "IBMPlexMono-Medm"))
                               (hstack :views 5
                                 (text "Lap 2" :color adaptive:363e62:bcc6e6)
                                 (text "0:00.50" :color adaptive:121733:f4f6ff :font "IBMPlexMono-Medm")
                                 (text "Fastest" :color adaptive:363e62:bcc6e6 :text-style caption1)
                                 (spacer)
                                 (text "0:01.75" :color adaptive:363e62:bcc6e6 :font "IBMPlexMono-Medm"))
                               (hstack :views 5
                                 (text "Lap 1" :color adaptive:363e62:bcc6e6)
                                 (text "0:01.25" :color adaptive:121733:f4f6ff :font "IBMPlexMono-Medm")
                                 (text "Slowest" :color adaptive:363e62:bcc6e6 :text-style caption1)
                                 (spacer)
                                 (text "0:01.25" :color adaptive:363e62:bcc6e6 :font "IBMPlexMono-Medm"))))
                           (shortcut)))
                       (vstack :views 0)))
                   (backdrop
                     (surface "" :width 470 :height 550 :pacing ambient :ticking #t :shader running))
                   (status-item "Stopwatch" :icon "symbol:stopwatch" :title "0:02" :items ("Start" "Lap" "Reset" "Show Stopwatch" "Quit Stopwatch"))))
    (click (button "Reset"))
    (expect-visible (text "0:00.00"))
    (expect-absent (text "Lap 1"))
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
                     (surface "" :width 470 :height 320 :pacing ambient :ticking #t :shader running))
                   (status-item "Stopwatch" :icon "symbol:stopwatch" :items ("Start" "Lap" "Reset" "Show Stopwatch" "Quit Stopwatch"))))))
