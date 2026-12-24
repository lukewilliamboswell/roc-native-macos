; Follow the first cue through a preset switch, then seek to the second
; while paused. Resuming through an empty cue clears the overlay.
(test "lyrics"
  (setup
    (audio-clock manual))
  (steps
    (drop "tests/fixtures/clicks.wav" "tests/fixtures/clicks.lrc")
    (await-work)
    (click (button "Next"))
    (await-work)
    (expect-audio-status :state "Stopped" :position 0 :duration 22000 :track 2)
    (click (button "Play"))
    (render 7000)
    (expect-accessible (surface "Visualizer, Orb Garden") :role image :label "Visualizer, Orb Garden" :help "Playing clicks")
    (expect-absent (text "The first line, at five seconds"))
    (press "cmd+l" :heard true)
    (expect-visible (text "The first line, at five seconds"))
    (expect-visible (text "The second line, at twelve"))
    (click (button "Echo Rings"))
    (expect-accessible (surface "Visualizer, Echo Rings") :role image :label "Visualizer, Echo Rings" :help "Playing clicks")
    (expect-visible (text "The first line, at five seconds"))
    (press "cmd+l" :heard true)
    (expect-absent (text "The first line, at five seconds"))
    (press "cmd+l" :heard true)
    (expect-visible (text "The first line, at five seconds"))
    (expect-audio-status :state "Playing" :position 7000 :track 2)
    (click (button "Pause"))
    (render 500)
    (expect-audio-status :state "Paused" :position 7000)
    (slide (slider 1) 13002)
    (render 100)
    (expect-audio-status :state "Paused" :position 13002)
    (expect-visible (text "The second line, at twelve"))
    (expect-absent (text "The first line, at five seconds"))
    (click (button "Play"))
    (render 7100)
    (expect-audio-status :state "Playing" :position 20102)
    (expect-absent (text "The second line, at twelve"))
    (frame)
    (expect-dump (window :width 760 :height 539 :title _
                   (vstack :views 1
                     (vstack :views 7
                       (hstack :views 7
                         (asset-image icon.png :pixels 1024x1024 :width 30 :height 30)
                         (text "Music" :text-style title2 :weight bold)
                         (text "clicks" :color secondary-label :text-style title3)
                         (spacer)
                         (hstack :views 2
                           (text "" :color red :text-style caption1)
                           (file-button "Add lyrics…"))
                         (hstack :views 2
                           (tooltip "Make lyrics smaller"
                             (button "Smaller Lyrics"))
                           (tooltip "Make lyrics larger"
                             (button "Larger Lyrics")))
                         (checkbox "Lyrics" :checked #t))
                       (hstack :views 2
                         (drop-zone
                           (overlay
                             (surface "Visualizer, Echo Rings" :width 506 :height 332 :pacing display :ticking #t :trail held
                               (space :fit 0.0 0.0 1000.0 1000.0 :scale 0.332 :offset 87.0 0.0)
                               (save)
                               (transform 1.000 0.000 0.000 1.000 500.000 500.000)
                               (transform 1.000 0.000 0.000 1.000 0.000 0.000)
                               (transform 0.690 0.000 0.000 0.690 0.000 0.000)
                               (opacity 1.000)
                               (stroke adaptive:b266ff:b266ff 12.0 0.0,-450.0 450.0,0.0 0.0,450.0 -450.0,0.0 0.0,-450.0 close)
                               (opacity 1.000)
                               (stroke adaptive:ff66d9:ff66d9 12.0 0.0,-450.0 450.0,0.0 0.0,450.0 -450.0,0.0 0.0,-450.0 close)
                               (restore))
                             (vstack :views 1
                               (hstack :views 2
                                 (spacer)
                                 (button "Read all")))))
                         (vstack :views 4
                           (hstack :views 2
                             (text "Presets" :text-style headline)
                             (spacer))
                           (text "Using Echo Rings" :color secondary-label :text-style caption1)
                           (box :border line:1:separator :fill text-background
                             (scroll :views 16 :height 190 :axis vertical :content-width _ :content-height _ :visible _
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Scope"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Spectrum Bars"))
                               (hstack :views 2
                                 (text "●" :color accent)
                                 (button "Echo Rings"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Liquid Drift"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Blur Corridor"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Superscope Bloom"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Flux Streaks"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Phase Scope"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Peak Meter"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Plasma Weave"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Hyperspace"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Mirror Shard"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Spectrum Fire"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Ripple Pool"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Orb Garden"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Sync Test"))))
                           (hstack :views 3
                             (button "New")
                             (button "Duplicate")
                             (button "Edit"))))
                       (box :border line:1:separator
                         (hstack :views 9
                           (text "0:20 / 0:22" :design monospaced-digits :weight medium)
                           (slider :value 20102.0)
                           (tooltip "Play previous track"
                             (button "Previous"))
                           (button "Pause")
                           (tooltip "Stop playback"
                             (button "Stop"))
                           (tooltip "Play next track"
                             (button "Next"))
                           (image speaker.wave.2.fill)
                           (slider :value 100.0)
                           (level "Signal level in decibels" :value -28 :min -60 :max 0 :style continuous)))
                       (segmented :items ("Hide Panels" "Queue" "EQ" "Editor") :selected "Hide Panels")
                       (status-text "Read the words of clicks.lrc." :color secondary-label :text-style callout)
                       (shortcut)
                       (shortcut)))))))
