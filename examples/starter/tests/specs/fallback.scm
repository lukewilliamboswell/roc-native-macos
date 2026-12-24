; Where shaders do not run (Core Graphics), a shaded preset draws its layers
; and its trail alone, and the window says "Simple visuals": Plasma Weave
; is its waveform and bars on its violet background. Nothing plays, so the
; picture does not depend on the analysis tap's timing.
(test "fallback"
  (steps
    ; The song is open, so its length shows.
    (await-work)
    (renderer cg)
    (select (list-row "Plasma Weave"))
    (frame 100)
    (expect-visible (text "Simple visuals"))
    (expect-probe (surface "Visualizer, Plasma Weave") 120 40 :r 10 :g 2 :b 19 :a 100)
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
                             (surface "Visualizer, Plasma Weave" :width 506 :height 332 :pacing display :ticking #t :shader fallback
                               (space :fit 0.0 0.0 1000.0 1000.0 :scale 0.332 :offset 87.0 0.0)
                               (save)
                               (transform 1.000 0.000 0.000 1.000 500.000 500.000)
                               (transform 1.000 0.000 0.000 1.000 0.000 0.000)
                               (opacity 1.000)
                               (opacity 1.000)
                               (restore)
                               (save)
                               (transform 1.000 0.000 0.000 1.000 500.000 500.000)
                               (transform 1.000 0.000 0.000 1.000 0.000 0.000)
                               (opacity 0.600)
                               (opacity 1.000)
                               (restore))
                             (vstack :views 0)))
                         (vstack :views 4
                           (hstack :views 3
                             (text "Presets" :text-style headline)
                             (spacer)
                             (text "Simple visuals" :color secondary-label :text-style caption1))
                           (text "Using Plasma Weave" :color secondary-label :text-style caption1)
                           (list :rows 16 :with-views 10 :selected 9 :height 190 :visible-from 2 :visible-to 9
                             (row :views 1
                               (text "Echo Rings"))
                             (row :views 1
                               (text "Liquid Drift"))
                             (row :views 1
                               (text "Blur Corridor"))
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
                       (shortcut)))))))
