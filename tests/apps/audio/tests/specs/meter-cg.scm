(test "meter-cg"
  (setup
    (audio-clock manual))
  (steps
    (renderer cg)
    (expect-absent (surface ""))
    (files "tests/fixtures/tones-44100.wav")
    (await-work)
    (click (button "Play"))
    (render 100)
    (expect-absent (surface ""))
    (toggle (checkbox "Measure levels"))
    (render 100)
    (frame 100)
    (expect-visible (surface ""))
    ; The visible glow is decorative. Only its controls and readings appear here.
    (expect-accessibility (window "audio" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (static-text :value "Player")
                              (progress-indicator "Playback position" :value 0.4 :enabled #f)
                              (button "Play Sample")
                              (button "Escape Assets")
                              (button "Choose Audio…")
                              (static-text :value "Drop an audio file here")
                              (static-text :value "tones-44100.wav · Playing · 0:00.20 / 0:00.50")
                              (slider "Position" :value 200
                                (value-indicator :value 200 :enabled #f))
                              (button "Play")
                              (button "Pause")
                              (button "Resume")
                              (button "Stop")
                              (static-text :value "Volume")
                              (slider "Volume" :value 100
                                (value-indicator :value 100 :enabled #f))
                              (static-text :value "Equalizer")
                              (check-box "Bypass" :value 0)
                              (button "Flat")
                              (static-text :value "32")
                              (slider "32 gain" :value 0
                                (value-indicator :value 0 :enabled #f))
                              (static-text :value "0 dB")
                              (static-text :value "64")
                              (slider "64 gain" :value 0
                                (value-indicator :value 0 :enabled #f))
                              (static-text :value "0 dB")
                              (static-text :value "125")
                              (slider "125 gain" :value 0
                                (value-indicator :value 0 :enabled #f))
                              (static-text :value "0 dB")
                              (static-text :value "250")
                              (slider "250 gain" :value 0
                                (value-indicator :value 0 :enabled #f))
                              (static-text :value "0 dB")
                              (static-text :value "500")
                              (slider "500 gain" :value 0
                                (value-indicator :value 0 :enabled #f))
                              (static-text :value "0 dB")
                              (static-text :value "1k")
                              (slider "1k gain" :value 0
                                (value-indicator :value 0 :enabled #f))
                              (static-text :value "0 dB")
                              (static-text :value "2k")
                              (slider "2k gain" :value 0
                                (value-indicator :value 0 :enabled #f))
                              (static-text :value "0 dB")
                              (static-text :value "4k")
                              (slider "4k gain" :value 0
                                (value-indicator :value 0 :enabled #f))
                              (static-text :value "0 dB")
                              (static-text :value "8k")
                              (slider "8k gain" :value 0
                                (value-indicator :value 0 :enabled #f))
                              (static-text :value "0 dB")
                              (static-text :value "16k")
                              (slider "16k gain" :value 0
                                (value-indicator :value 0 :enabled #f))
                              (static-text :value "0 dB")
                              (static-text :value "Preamp")
                              (slider "Preamp gain" :value 0
                                (value-indicator :value 0 :enabled #f))
                              (static-text :value "0 dB")
                              (check-box "Measure levels" :value 1)
                              (static-text :value "level -20 dB · peak -14 dB · loudest 4k–5k")
                              (level-indicator "RMS level" :value 40)
                              (static-text :value "Loaded: 0:00.50, 44100 Hz, 1 channel"))))
    (expect-probe (surface "") 282 16 :r 89 :g 92 :b 91 :a 100)
    (expect-dump (window :width 640 :height 595
                   (vstack :views 1
                     (vstack :views 6
                       (hstack :views 7
                         (image music.note)
                         (text "Player" :text-style title2 :weight semibold)
                         (spinner "Playback position" 200/500)
                         (spacer)
                         (button "Play Sample")
                         (button "Escape Assets")
                         (file-button "Choose Audio…"))
                       (drop-zone
                         (text "Drop an audio file here" :color secondary-label :text-style headline))
                       (box
                         (vstack :views 3
                           (text "tones-44100.wav · Playing · 0:00.20 / 0:00.50" :design monospaced-digits :text-style headline)
                           (slider :value 200.0)
                           (hstack :views 7
                             (button "Play")
                             (button "Pause")
                             (button "Resume")
                             (button "Stop")
                             (spacer)
                             (text "Volume" :color secondary-label :text-style caption1)
                             (slider :value 100.0))))
                       (box
                         (vstack :views 2
                           (hstack :views 4
                             (text "Equalizer" :text-style headline)
                             (spacer)
                             (checkbox "Bypass" :checked #f)
                             (button "Flat"))
                           (vstack :views 11
                             (hstack :views 3
                               (text "32" :color secondary-label :text-style caption1)
                               (slider :value 0.0)
                               (text "0 dB" :color secondary-label :design monospaced-digits :text-style caption1))
                             (hstack :views 3
                               (text "64" :color secondary-label :text-style caption1)
                               (slider :value 0.0)
                               (text "0 dB" :color secondary-label :design monospaced-digits :text-style caption1))
                             (hstack :views 3
                               (text "125" :color secondary-label :text-style caption1)
                               (slider :value 0.0)
                               (text "0 dB" :color secondary-label :design monospaced-digits :text-style caption1))
                             (hstack :views 3
                               (text "250" :color secondary-label :text-style caption1)
                               (slider :value 0.0)
                               (text "0 dB" :color secondary-label :design monospaced-digits :text-style caption1))
                             (hstack :views 3
                               (text "500" :color secondary-label :text-style caption1)
                               (slider :value 0.0)
                               (text "0 dB" :color secondary-label :design monospaced-digits :text-style caption1))
                             (hstack :views 3
                               (text "1k" :color secondary-label :text-style caption1)
                               (slider :value 0.0)
                               (text "0 dB" :color secondary-label :design monospaced-digits :text-style caption1))
                             (hstack :views 3
                               (text "2k" :color secondary-label :text-style caption1)
                               (slider :value 0.0)
                               (text "0 dB" :color secondary-label :design monospaced-digits :text-style caption1))
                             (hstack :views 3
                               (text "4k" :color secondary-label :text-style caption1)
                               (slider :value 0.0)
                               (text "0 dB" :color secondary-label :design monospaced-digits :text-style caption1))
                             (hstack :views 3
                               (text "8k" :color secondary-label :text-style caption1)
                               (slider :value 0.0)
                               (text "0 dB" :color secondary-label :design monospaced-digits :text-style caption1))
                             (hstack :views 3
                               (text "16k" :color secondary-label :text-style caption1)
                               (slider :value 0.0)
                               (text "0 dB" :color secondary-label :design monospaced-digits :text-style caption1))
                             (hstack :views 3
                               (text "Preamp" :color secondary-label :text-style caption1)
                               (slider :value 0.0)
                               (text "0 dB" :color secondary-label :design monospaced-digits :text-style caption1)))))
                       (box
                         (vstack :views 2
                           (hstack :views 3
                             (checkbox "Measure levels" :checked #t)
                             (spacer)
                             (text "level -20 dB · peak -14 dB · loudest 4k–5k" :design monospaced-digits))
                           (overlay :vertical center
                             (surface "" :width 564 :height 32 :pacing display :ticking #t :shader fallback)
                             (level "RMS level" :value 40 :max 60 :style continuous))))
                       (text "Loaded: 0:00.50, 44100 Hz, 1 channel" :color secondary-label :text-style caption1)))))
    (toggle (checkbox "Measure levels"))
    (expect-absent (surface ""))
    (toggle (checkbox "Measure levels"))
    (click (button "Pause"))
    (render 100)
    (expect-absent (surface ""))))
