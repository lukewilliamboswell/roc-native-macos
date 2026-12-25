; Choosing presets from the list: each draws its own scene on the surface
; (Echo Rings with a trail, Spectrum Bars from the bands), and the Lyrics
; choice, which belongs to the player, survives the switches. A switch
; makes a new scene and no new views; between two presets without
; shaders (whose status reports arrive in their own time), its
; allocations are bounded.
(test "presets"
  (steps
    ; The song is open, so its length shows.
    (await-work)
    (select (list-row "Scope"))
    (frame)
    (mark-metrics)
    (select (list-row "Echo Rings"))
    (expect-allocations-at-most :dev 240)
    (expect-metric-delta create_element 0)
    (frame)
    (expect-surfaces :shown 1 :ticking 1)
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
                             (surface "Visualizer, Echo Rings" :width 506 :height 332 :pacing display :ticking #t :trail held
                               (space :fit 0.0 0.0 1000.0 1000.0 :scale 0.332 :offset 87.0 0.0)
                               (save)
                               (transform 1.000 0.000 0.000 1.000 500.000 500.000)
                               (transform 1.000 0.000 0.000 1.000 0.000 0.000)
                               (transform 0.333 0.000 0.000 0.333 0.000 0.000)
                               (opacity 1.000)
                               (stroke adaptive:b266ff:b266ff 12.0 0.0,-450.0 450.0,0.0 0.0,450.0 -450.0,0.0 0.0,-450.0 close)
                               (opacity 1.000)
                               (stroke adaptive:ff66d9:ff66d9 12.0 0.0,-450.0 450.0,0.0 0.0,450.0 -450.0,0.0 0.0,-450.0 close)
                               (restore))
                             (vstack :views 0)))
                         (vstack :views 4
                           (hstack :views 2
                             (text "Presets" :text-style headline)
                             (spacer))
                           (text "Using Echo Rings" :color secondary-label :text-style caption1)
                           (list :rows 16 :with-views 8 :selected 2 :height 190 :visible-from 0 :visible-to 7
                             (row :views 1
                               (text "Scope"))
                             (row :views 1
                               (text "Spectrum Bars"))
                             (row :views 1 :selected #t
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
    (select (list-row "Spectrum Bars"))
    (toggle (checkbox "Lyrics"))
    (select (list-row "Scope"))
    (frame)
    (expect-checked (checkbox "Lyrics") true)
    (expect-dump (window :width 760 :height 539 :title _
                   (vstack :views 1
                     (vstack :views 7
                       (hstack :views 7
                         (asset-image icon.png :pixels 1024x1024 :width 30 :height 30)
                         (text "Music" :text-style title2 :weight bold)
                         (text "Polymorphic Defunctionalization Through Lambda Set Specialization" :color secondary-label :text-style title3)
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
                             (surface "Visualizer, Scope" :width 506 :height 332 :pacing display :ticking #t
                               (space :fit 0.0 0.0 1000.0 1000.0 :scale 0.332 :offset 87.0 0.0)
                               (save)
                               (transform 1.000 0.000 0.000 1.000 500.000 500.000)
                               (transform 1.000 0.000 0.000 1.000 0.000 0.000)
                               (opacity 1.000)
                               (opacity 1.000)
                               (restore))
                             (vstack :views 1
                               (hstack :views 2
                                 (spacer)
                                 (button "Read all")))))
                         (vstack :views 4
                           (hstack :views 2
                             (text "Presets" :text-style headline)
                             (spacer))
                           (text "Using Scope" :color secondary-label :text-style caption1)
                           (list :rows 16 :with-views 8 :selected 0 :height 190 :visible-from 0 :visible-to 7
                             (row :views 1 :selected #t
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
                       (shortcut)))))))
