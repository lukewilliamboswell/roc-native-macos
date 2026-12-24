; Edit a blank preset into Ember Tunnel, export it through a worker, and
; check its bass mapping and trail. The saved preset and Lyrics setting
; survive a reload.
(test "ember"
  (setup
    (worker-pool 1))
  (steps
    (click (button "New"))
    (fill (text-area) "{\"version\": 1, \"id\": \"user.untitled\", \"name\": \"Untitled\", \"background\": \"#0B0705\", \"layers\": [{\"type\": \"circular-waveform\", \"colors\": [\"#FF8C1A\", \"#FFD27A\"], \"size\": 200, \"thickness\": 25, \"opacity\": 100, \"mappings\": [{\"feature\": \"bass\", \"property\": \"size\", \"from\": 200, \"to\": 380}, {\"feature\": \"treble\", \"property\": \"brightness\", \"from\": 40, \"to\": 100}]}], \"feedback\": {\"enabled\": true, \"zoom\": 1030, \"rotation\": 0, \"half_life_ms\": 300}}")
    (fill (text-field "Preset name") "Ember Tunnel")
    (click (button "Save As"))
    (expect-visible (text "Saved Ember Tunnel."))
    (click (button "Export…"))
    (await-work)
    (expect-workers :answered 1 :lost 0)
    (save-file-at "ember-tunnel.json")
    (await-work)
    (expect-visible (text "Exported ember-tunnel.json."))
    (choose "Hide Panels")
    (select (list-row "Scope"))
    (frame)
    (select (list-row "Ember Tunnel"))
    (toggle (checkbox "Lyrics"))
    ; A mounted Ui.window keeps its native frame across a reload.
    (reload)
    (frame)
    (expect-checked (checkbox "Lyrics") true)
    (expect-dump (window :width 760 :height 840 :title _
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
                             (surface "Visualizer, Ember Tunnel" :width 506 :height 633 :pacing display :ticking #t :trail held
                               (space :fit 0.0 0.0 1000.0 1000.0 :scale 0.506 :offset 0.0 63.5)
                               (save)
                               (transform 1.000 0.000 0.000 1.000 500.000 500.000)
                               (transform 1.000 0.000 0.000 1.000 0.000 0.000)
                               (transform 0.526 0.000 0.000 0.526 0.000 0.000)
                               (opacity 1.000)
                               (opacity 0.400)
                               (restore))
                             (vstack :views 1
                               (hstack :views 2
                                 (spacer)
                                 (button "Read all")))))
                         (vstack :views 4
                           (hstack :views 2
                             (text "Presets" :text-style headline)
                             (spacer))
                           (text "Using Ember Tunnel" :color secondary-label :text-style caption1)
                           (list :rows 17 :with-views 8 :selected 16 :height 190 :visible-from 0 :visible-to 7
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
                       (shortcut)))))))
