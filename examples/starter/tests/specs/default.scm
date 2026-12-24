; A new app starts with the default song queued, loaded from assets/ and
; ready to play, its timed lyrics read, under Orb Garden: Play, ten
; seconds in, shows the second line with Lyrics on, and the surface's
; measurements are of the song now playing, in order, none skipped. (The
; window measured is about a window's half behind the rendered playhead;
; its exact time is the analysis tap's, so it is not pinned here.)
(test "default"
  (setup
    (audio-clock manual))
  (steps
    (await-work)
    (expect-accessible (slider "Position") :role slider :label "Position")
    (expect-accessible (slider "Volume") :role slider :label "Volume")
    (expect-audio-status :state "Stopped" :position 0 :track 1 :ended 0)
    (frame)
    (expect-accessibility (window _ :enabled #f
                            (scroll-area :enabled #f
                              (static-text :value "Music")
                              (static-text :value "Polymorphic Defunctionalization Through Lambda Set Specialization")
                              (static-text :value "")
                              (button "Add lyrics…")
                              (check-box "Lyrics" :value 0)
                              (image "Visualizer, Orb Garden" :enabled #f)
                              (static-text :value "Presets")
                              (static-text :value "Simple visuals")
                              (static-text :value "Using Orb Garden")
                              (scroll-area :enabled #f
                                (table "Presets" :rows 16
                                  (unknown :enabled #f
                                    (static-text :value "Scope"))
                                  (unknown :enabled #f
                                    (static-text :value "Spectrum Bars"))
                                  (unknown :enabled #f
                                    (static-text :value "Echo Rings"))
                                  (unknown :enabled #f
                                    (static-text :value "Liquid Drift"))
                                  (unknown :enabled #f
                                    (static-text :value "Blur Corridor"))
                                  (unknown :enabled #f
                                    (static-text :value "Superscope Bloom"))
                                  (unknown :enabled #f
                                    (static-text :value "Flux Streaks"))
                                  (unknown :enabled #f
                                    (static-text :value "Phase Scope"))
                                  (more))
                                (scroll-bar :value 0
                                  (value-indicator :value 0 :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)))
                              (button "New")
                              (button "Duplicate")
                              (button "Edit")
                              (static-text :value "0:00 / 2:59")
                              (slider "Position" :value "0 seconds"
                                (value-indicator :value 0 :enabled #f))
                              (button "Previous" :help "Play previous track")
                              (button "Play" :focused #t)
                              (button "Stop" :help "Stop playback")
                              (button "Next" :help "Play next track")
                              (slider "Volume" :value 100
                                (value-indicator :value 100 :enabled #f))
                              (level-indicator "Signal level in decibels" :value -60)
                              (radio-group "Player panel"
                                (radio-button "Hide Panels" :value 1)
                                (radio-button "Queue" :value 0)
                                (radio-button "EQ" :value 0)
                                (radio-button "Editor" :value 0))
                              (static-text :value "Press Play for the default song. Choose File > Open… or drop songs here, with their .lrc or .txt lyrics."))))
    (expect-dump (window :width 760 :height 539 :title _
                   (vstack :views 1
                     (vstack :views 7
                       (hstack :views 6
                         (asset-image icon.png :pixels 1024x1024 :width 30 :height 30)
                         (text "Music" :text-style title2 :weight bold)
                         (text "Polymorphic Defunctionalization Through Lambda Set Specialization" :color secondary-label :text-style title3)
                         (spacer)
                         (hstack :views 2
                           (text "" :color red :text-style caption1)
                           (file-button "Add lyrics…"))
                         (checkbox "Lyrics" :checked #f))
                       (hstack :views 2
                         (drop-zone
                           (overlay
                             (surface "Visualizer, Orb Garden" :width 506 :height 332 :pacing display :ticking #t :trail held :shader fallback
                               (space :fit 0.0 0.0 1000.0 1000.0 :scale 0.332 :offset 87.0 0.0)
                               (save)
                               (transform 1.000 0.000 0.000 1.000 500.000 500.000)
                               (transform 1.000 0.000 0.000 1.000 0.000 0.000)
                               (transform 0.467 0.000 0.000 0.467 0.000 0.000)
                               (opacity 1.000)
                               (opacity 1.000)
                               (stroke adaptive:ff3fc8:ff3fc8 24.0 0.0,-150.0 150.0,0.0 0.0,150.0 -150.0,0.0 0.0,-150.0 close)
                               (restore)
                               (save)
                               (transform 1.000 0.000 0.000 1.000 500.000 500.000)
                               (transform 1.000 0.000 0.000 1.000 0.000 0.000)
                               (transform 0.462 0.000 0.000 0.462 0.000 0.000)
                               (opacity 1.000)
                               (opacity 1.000)
                               (stroke adaptive:22e0d0:22e0d0 24.0 0.0,-130.0 130.0,0.0 0.0,130.0 -130.0,0.0 0.0,-130.0 close)
                               (restore)
                               (save)
                               (transform 1.000 0.000 0.000 1.000 500.000 500.000)
                               (transform 1.000 0.000 0.000 1.000 0.000 0.000)
                               (transform 0.417 0.000 0.000 0.417 0.000 0.000)
                               (opacity 1.000)
                               (opacity 1.000)
                               (stroke adaptive:ff9a2a:ff9a2a 24.0 0.0,-120.0 120.0,0.0 0.0,120.0 -120.0,0.0 0.0,-120.0 close)
                               (restore))
                             (vstack :views 0)))
                         (vstack :views 4
                           (hstack :views 3
                             (text "Presets" :text-style headline)
                             (spacer)
                             (text "Simple visuals" :color secondary-label :text-style caption1))
                           (text "Using Orb Garden" :color secondary-label :text-style caption1)
                           (list :rows 16 :with-views 8 :selected 14 :height 190 :visible-from 0 :visible-to 7
                             (row :views 1
                               (text "Scope"))
                             (row :views 1
                               (text "Spectrum Bars"))
                             (row :views 1
                               (text "Echo Rings"))
                             (more))
                           (hstack :views 3
                             (button "New")
                             (button "Duplicate")
                             (button "Edit"))))
                       (box :border line:1:separator
                         (hstack :views 9
                           (text "0:00 / 2:59" :design monospaced-digits :weight medium)
                           (slider :value 0.0)
                           (tooltip "Play previous track"
                             (button "Previous"))
                           (button "Play")
                           (tooltip "Stop playback"
                             (button "Stop"))
                           (tooltip "Play next track"
                             (button "Next"))
                           (image speaker.wave.2.fill)
                           (slider :value 100.0)
                           (level "Signal level in decibels" :value -60 :min -60 :max 0 :style continuous)))
                       (segmented :items ("Hide Panels" "Queue" "EQ" "Editor") :selected "Hide Panels")
                       (status-text "Press Play for the default song. Choose File > Open… or drop songs here, with their .lrc or .txt lyrics." :color secondary-label :text-style callout)
                       (shortcut)
                       (shortcut)))))
    (toggle (checkbox "Lyrics"))
    (click (button "Play"))
    (render 10000)
    (expect-audio-status :state "Playing" :position 10000 :track 1)
    (expect-snapshot :present true :rate 44100 :finite true)
    (expect-history :current true :ordered true :skipped false)
    (expect-visible (text "Three amps hum and the fourth one squeals."))
    (expect-visible (text "One good KNOCK from the flat upstairs"))
    (frame 100)
    (frame 100)
    (screenshot "readme")))
