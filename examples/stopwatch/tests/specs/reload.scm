; Reload replaces the store and cancels both intervals, even with the Timer tab open.
(test "reload"
  (setup (initial-time 1700000000000))
  (steps
    (click (button "Start"))
    (advance-time 0)
    (advance-time 300)
    (tick-interval 47)
    (click (button "Lap"))
    (choose "Timer")
    (click (button "Start"))
    (advance-time 0)
    (expect-interval 47 2)
    (reload)
    (expect-interval 47 0)
    (expect-text (segmented) "Stopwatch")
    (expect-visible (text "0:00.00"))
    (expect-absent (text "Lap 1"))
    (expect-dump (window :width 470 :height 330 :title-bar transparent :title "stopwatch"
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
                     (surface "" :width 470 :height 358 :pacing ambient :ticking #t :shader fallback))
                   (status-item "Stopwatch" :icon "symbol:stopwatch" :items ("Start" "Lap" "Reset" "Show Stopwatch" "Quit Stopwatch"))))
    ; Before and after the focused view, the key goes over the new page's one shortcut.
    (press "l" :heard true)
    (expect-work (shortcut-visit = 2))
    (click (button "Start"))
    (advance-time 0)
    (advance-time 200)
    (tick-interval 47)
    (expect-visible (text "0:00.20"))
    (click (button "Stop"))
    (click (button "Reset"))
    (expect-visible (text "0:00.00"))))
