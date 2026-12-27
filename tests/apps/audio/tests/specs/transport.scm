; Play, Pause, a seek while paused, and Resume from there; the allocations
; a resumed second of playback makes stay bounded.
(test "transport"
  (setup
    (audio-clock manual))
  (steps
    (expect-text (spinner "Playback position") "idle")
    (files "tests/fixtures/clicks.wav")
    (await-work)
    (click (button "Play"))
    (render 300)
    (expect-audio-status :state "Playing" :position 300 :duration 1000 :track 1 :ended 0 :analysis false)
    (click (button "Pause"))
    (render 200)
    (expect-audio-status :state "Paused" :position 300 :duration 1000 :track 1 :ended 0 :analysis false)
    (slide (slider 1) 800)
    (expect-text (spinner "Playback position") "800/1000")
    (expect-audio-status :state "Paused" :position 800 :duration 1000 :track 1 :ended 0 :analysis false)
    (mark-metrics)
    (click (button "Resume"))
    (render 100)
    (expect-audio-status :state "Playing" :position 900 :duration 1000 :track 1 :ended 0 :analysis false)
    ; Playback updates the position and spinner without recomputing EQ controls.
    (expect-allocations-at-most :dev 181)
    (expect-dump (window :width 640 :height 595
                   (vstack :views 1
                     (vstack :views 6
                       (hstack :views 7
                         (image music.note)
                         (text "Player" :text-style title2 :weight semibold)
                         (spinner "Playback position" 900/1000)
                         (spacer)
                         (button "Play Sample")
                         (button "Escape Assets")
                         (file-button "Choose Audio…"))
                       (drop-zone
                         (text "Drop an audio file here" :color secondary-label :text-style headline))
                       (box
                         (vstack :views 3
                           (text "clicks.wav · Playing · 0:00.90 / 0:01.00" :design monospaced-digits :text-style headline)
                           (slider :value 900.0)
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
                             (checkbox "Measure levels" :checked #f)
                             (spacer)
                             (text "—" :design monospaced-digits))
                           (overlay :vertical center
                             (box :fill adaptive:e2ebe8:233330
                               (spacer))
                             (level "RMS level" :value 0 :max 60 :style continuous))))
                       (text "Loaded: 0:01.00, 22050 Hz, 1 channel" :color secondary-label :text-style caption1)))))))
