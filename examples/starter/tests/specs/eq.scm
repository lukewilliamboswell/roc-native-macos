; A 12 dB cut at 250 Hz lowers that tone in both the output and the
; visualizer measurements. The 4 kHz tone stays steady, Flat restores
; the cut, and the volume changes the output alone.
(test "eq"
  (setup
    (audio-clock manual))
  (steps
    (drop "tests/fixtures/tones-44100.wav")
    (click (button "Next"))
    (await-work)
    (click (button "Play"))
    (render 100)
    (expect-tone 250 -20)
    (expect-tone 4000 -20)
    (expect-snapshot :present true :loudest "7 -20, 18 -20")
    (expect-text (level "Signal level in decibels") "-20")
    (choose "EQ")
    (expect-checked (disclosure "Bands") true)
    (expect-accessible (group-box "Equalizer") :role group :label "Equalizer")
    (expect-accessible (disclosure "Bands") :role disclosure-triangle :label "Bands" :value "1")
    (expect-visible (text "250 Hz"))
    (toggle (disclosure "Bands"))
    (expect-checked (disclosure "Bands") false)
    (expect-accessible (disclosure "Bands") :role disclosure-triangle :label "Bands" :value "0")
    (expect-absent (text "250 Hz"))
    (expect-text (within (group-box "Equalizer") (slider "Preamp")) "0")
    (toggle (disclosure "Bands"))
    (expect-checked (disclosure "Bands") true)
    (expect-visible (text "250 Hz"))
    (expect-accessible (slider "250 Hz") :role slider :label "250 Hz" :value 0)
    (slide (slider "250 Hz") -120)
    (render 100)
    (expect-eq :bypass false :preamp 0 :bands "0 0 0 -12 0 0 0 0 0 0" :volume 100)
    (expect-tone 250 -32)
    (expect-tone 4000 -20)
    (expect-snapshot :present true :loudest "7 -32, 18 -20")
    (click (button "Flat"))
    (render 100)
    (expect-eq :bypass false :preamp 0 :bands "0 0 0 0 0 0 0 0 0 0" :volume 100)
    (expect-tone 250 -20)
    (slide (slider "Volume") 50)
    (render 100)
    (expect-eq :volume 50)
    (expect-snapshot :present true :loudest "7 -20, 18 -20")
    (expect-accessibility (window _ :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (static-text :value "Music")
                              (static-text :value "tones-44100")
                              (static-text :value "")
                              (button "Add lyrics…")
                              (check-box "Lyrics" :value 0)
                              (image "Visualizer, Orb Garden" :help "Playing tones-44100" :enabled #f)
                              (static-text :value "Presets")
                              (static-text :value "Simple visuals")
                              (static-text :value "Using Orb Garden")
                              (scroll-area :enabled #f
                                (static-text :value "")
                                (button "Scope")
                                (static-text :value "")
                                (button "Spectrum Bars")
                                (static-text :value "")
                                (button "Echo Rings")
                                (static-text :value "")
                                (button "Liquid Drift")
                                (static-text :value "")
                                (button "Blur Corridor")
                                (static-text :value "")
                                (button "Superscope Bloom")
                                (static-text :value "")
                                (button "Flux Streaks")
                                (static-text :value "")
                                (button "Phase Scope")
                                (static-text :value "")
                                (button "Peak Meter")
                                (static-text :value "")
                                (button "Plasma Weave")
                                (static-text :value "")
                                (button "Hyperspace")
                                (static-text :value "")
                                (button "Mirror Shard")
                                (static-text :value "")
                                (button "Spectrum Fire")
                                (static-text :value "")
                                (button "Ripple Pool")
                                (static-text :value "●")
                                (button "Orb Garden")
                                (static-text :value "")
                                (button "Sync Test")
                                (scroll-bar :value 0
                                  (value-indicator :value 0 :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)))
                              (button "New")
                              (button "Duplicate")
                              (button "Edit")
                              (static-text :value "0:00 / 0:00")
                              (slider "Position" :value 800
                                (value-indicator :value 800 :enabled #f))
                              (button "Previous" :help "Play previous track")
                              (button "Pause")
                              (button "Stop" :help "Stop playback")
                              (button "Next" :help "Play next track")
                              (slider "Volume" :value 50
                                (value-indicator :value 50 :enabled #f))
                              (level-indicator "Signal level in decibels" :value -20)
                              (radio-group "Player panel"
                                (radio-button "Hide Panels" :value 0)
                                (radio-button "Queue" :value 0)
                                (radio-button "EQ" :value 1)
                                (radio-button "Editor" :value 0))
                              (static-text :value "Added 1 song.")
                              (scroll-area :enabled #f
                                (group "Equalizer" :enabled #f
                                  (check-box "Bypass" :value 0)
                                  (button "Flat" :enabled #f)
                                  (static-text :value "Preamp")
                                  (slider "Preamp" :value 0
                                    (value-indicator :value 0 :enabled #f))
                                  (static-text :value "0.0 dB")
                                  (disclosure-triangle "Bands" :value 1)
                                  (static-text :value "Bands")
                                  (static-text :value "32 Hz")
                                  (slider "32 Hz" :value 0
                                    (value-indicator :value 0 :enabled #f))
                                  (static-text :value "0.0 dB")
                                  (static-text :value "64 Hz")
                                  (slider "64 Hz" :value 0
                                    (value-indicator :value 0 :enabled #f))
                                  (static-text :value "0.0 dB")
                                  (static-text :value "125 Hz")
                                  (slider "125 Hz" :value 0
                                    (value-indicator :value 0 :enabled #f))
                                  (static-text :value "0.0 dB")
                                  (static-text :value "250 Hz")
                                  (slider "250 Hz" :value 0
                                    (value-indicator :value 0 :enabled #f))
                                  (static-text :value "0.0 dB")
                                  (static-text :value "500 Hz")
                                  (slider "500 Hz" :value 0
                                    (value-indicator :value 0 :enabled #f))
                                  (static-text :value "0.0 dB")
                                  (static-text :value "1 kHz")
                                  (slider "1 kHz" :value 0
                                    (value-indicator :value 0 :enabled #f))
                                  (static-text :value "0.0 dB")
                                  (static-text :value "2 kHz")
                                  (slider "2 kHz" :value 0
                                    (value-indicator :value 0 :enabled #f))
                                  (static-text :value "0.0 dB")
                                  (static-text :value "4 kHz")
                                  (slider "4 kHz" :value 0
                                    (value-indicator :value 0 :enabled #f))
                                  (static-text :value "0.0 dB")
                                  (static-text :value "8 kHz")
                                  (slider "8 kHz" :value 0
                                    (value-indicator :value 0 :enabled #f))
                                  (static-text :value "0.0 dB")
                                  (static-text :value "16 kHz")
                                  (slider "16 kHz" :value 0
                                    (value-indicator :value 0 :enabled #f))
                                  (static-text :value "0.0 dB")
                                  (static-text :value "Picture sync")
                                  (button "Sync Test")
                                  (static-text :value "Offset")
                                  (slider "Offset" :value 0
                                    (value-indicator :value 0 :enabled #f))
                                  (static-text :value "0 ms")
                                  (static-text :value "Equalizer"))
                                (scroll-bar :value 0
                                  (value-indicator :value 0 :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f))))))
    (expect-dump (window :width 760 :height 840 :title _
                   (vstack :views 1
                     (vstack :views 8
                       (hstack :views 6
                         (asset-image icon.png :pixels 1024x1024 :width 30 :height 30)
                         (text "Music" :text-style title2 :weight bold)
                         (text "tones-44100" :color secondary-label :text-style title3)
                         (spacer)
                         (hstack :views 2
                           (text "" :color red :text-style caption1)
                           (file-button "Add lyrics…"))
                         (checkbox "Lyrics" :checked #f))
                       (hstack :views 2
                         (drop-zone
                           (overlay
                             (surface "Visualizer, Orb Garden" :width 506 :height 332 :pacing display :ticking #t :trail empty :shader fallback
                               (space :fit 1000.0 1000.0 :scale 0.332 :offset 87.0 0.0))
                             (vstack :views 0)))
                         (vstack :views 4
                           (hstack :views 3
                             (text "Presets" :text-style headline)
                             (spacer)
                             (text "Simple visuals" :color secondary-label :text-style caption1))
                           (text "Using Orb Garden" :color secondary-label :text-style caption1)
                           (box :border line:1:separator :fill text-background
                             (scroll :views 16 :height 190 :axis vertical :content-width _ :content-height _ :visible _
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Scope"))
                               (hstack :views 2
                                 (text "" :color accent)
                                 (button "Spectrum Bars"))
                               (hstack :views 2
                                 (text "" :color accent)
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
                                 (text "●" :color accent)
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
                           (text "0:00 / 0:00" :design monospaced-digits :weight medium)
                           (slider :value 800.0)
                           (tooltip "Play previous track"
                             (button "Previous"))
                           (button "Pause")
                           (tooltip "Stop playback"
                             (button "Stop"))
                           (tooltip "Play next track"
                             (button "Next"))
                           (image speaker.wave.2.fill)
                           (slider :value 50.0)
                           (level "Signal level in decibels" :value -20 :min -60 :max 0 :style continuous)))
                       (segmented :items ("Hide Panels" "Queue" "EQ" "Editor") :selected "EQ")
                       (scroll :views 1 :height 289 :axis vertical :content-width _ :content-height _ :visible _
                         (vstack :views 1
                           (group-box "Equalizer"
                             (vstack :views 4
                               (hstack :views 3
                                 (spacer)
                                 (checkbox "Bypass" :checked #f)
                                 (button "Flat" :enabled #f))
                               (hstack :views 3
                                 (text "Preamp" :color secondary-label :text-style caption1)
                                 (slider :value 0.0)
                                 (text "0.0 dB" :design monospaced-digits :text-style caption1))
                               (vstack :views 2
                                 (hstack :views 2
                                   (disclosure "Bands" :expanded #t)
                                   (text "Bands"))
                                 (vstack :views 10
                                   (hstack :views 3
                                     (text "32 Hz" :color secondary-label :text-style caption1)
                                     (slider :value 0.0)
                                     (text "0.0 dB" :design monospaced-digits :text-style caption1))
                                   (hstack :views 3
                                     (text "64 Hz" :color secondary-label :text-style caption1)
                                     (slider :value 0.0)
                                     (text "0.0 dB" :design monospaced-digits :text-style caption1))
                                   (hstack :views 3
                                     (text "125 Hz" :color secondary-label :text-style caption1)
                                     (slider :value 0.0)
                                     (text "0.0 dB" :design monospaced-digits :text-style caption1))
                                   (hstack :views 3
                                     (text "250 Hz" :color secondary-label :text-style caption1)
                                     (slider :value 0.0)
                                     (text "0.0 dB" :design monospaced-digits :text-style caption1))
                                   (hstack :views 3
                                     (text "500 Hz" :color secondary-label :text-style caption1)
                                     (slider :value 0.0)
                                     (text "0.0 dB" :design monospaced-digits :text-style caption1))
                                   (hstack :views 3
                                     (text "1 kHz" :color secondary-label :text-style caption1)
                                     (slider :value 0.0)
                                     (text "0.0 dB" :design monospaced-digits :text-style caption1))
                                   (hstack :views 3
                                     (text "2 kHz" :color secondary-label :text-style caption1)
                                     (slider :value 0.0)
                                     (text "0.0 dB" :design monospaced-digits :text-style caption1))
                                   (hstack :views 3
                                     (text "4 kHz" :color secondary-label :text-style caption1)
                                     (slider :value 0.0)
                                     (text "0.0 dB" :design monospaced-digits :text-style caption1))
                                   (hstack :views 3
                                     (text "8 kHz" :color secondary-label :text-style caption1)
                                     (slider :value 0.0)
                                     (text "0.0 dB" :design monospaced-digits :text-style caption1))
                                   (hstack :views 3
                                     (text "16 kHz" :color secondary-label :text-style caption1)
                                     (slider :value 0.0)
                                     (text "0.0 dB" :design monospaced-digits :text-style caption1))))
                               (vstack :views 2
                                 (hstack :views 3
                                   (text "Picture sync" :text-style headline)
                                   (spacer)
                                   (button "Sync Test"))
                                 (hstack :views 3
                                   (text "Offset" :color secondary-label :text-style caption1)
                                   (slider :value 0.0)
                                   (text "0 ms" :design monospaced-digits :text-style caption1)))))))
                       (status-text "Added 1 song." :color secondary-label :text-style callout)
                       (shortcut)
                       (shortcut)))))))
