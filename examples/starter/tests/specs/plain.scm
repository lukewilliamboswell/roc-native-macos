; A song dropped with a lyric file of another name stays unpaired; Add
; lyrics… attaches plain text to the current song, read through the
; bounded file API, and the overlay shows its verses whole.
(test "plain"
  (steps
    (drop "tests/fixtures/clicks.wav" "tests/fixtures/verses.txt")
    (expect-visible (text "Added 1 song; 1 file left out."))
    (click (button "Next"))
    (toggle (checkbox "Lyrics"))
    (files (file-button "Add lyrics…") "tests/fixtures/verses.txt")
    (await-work)
    (expect-visible (text "Read the words of verses.txt."))
    (choose (segmented) "Queue")
    (expect-dump (window :width 760 :height 840 :title _
                   (vstack :views 1
                     (vstack :views 8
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
                             (surface "Visualizer, Orb Garden" :width 506 :height 332 :pacing display :ticking #t :trail empty :shader fallback
                               (space :fit 0.0 0.0 1000.0 1000.0 :scale 0.332 :offset 87.0 0.0))
                             (vstack :views 1
                               (box :fill adaptive:141210:141210
                                 (vstack :views 1
                                   (scroll :views 1 :height 140 :axis vertical :content-width _ :content-height _ :visible _
                                     (text "A click, and then the quiet,\na click, and then the room.\n\nCount them in the silence:\none, and two, and boom." :color adaptive:f4f1ea:f4f1ea :font-size 15)))))))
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
                           (text "0:00 / 0:22" :design monospaced-digits :weight medium)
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
                       (segmented :items ("Hide Panels" "Queue" "EQ" "Editor") :selected "Queue")
                       (scroll :views 1 :height 289 :axis vertical :content-width _ :content-height _ :visible _
                         (vstack :views 1
                           (vstack :views 2
                             (hstack :views 3
                               (text "Queue · 2 songs of 60" :text-style headline)
                               (spacer)
                               (button "Clear Queue"))
                             (scroll :views 2 :height 160 :axis vertical :content-width _ :content-height _ :visible _
                               (context-menu :items ("Play" "Remove from Queue")
                                 (hstack :views 6
                                   (text "1." :color secondary-label :design monospaced-digits)
                                   (text "Polymorphic Defunctionalization Through Lambda Set Specialization")
                                   (spacer)
                                   (text "timed lyrics" :color secondary-label :text-style caption1)
                                   (tooltip "Play Polymorphic Defunctionalization Through Lambda Set Specialization"
                                     (button "Play Polymorphic Defunctionalization Through Lambda Set Specialization"))
                                   (tooltip "Remove Polymorphic Defunctionalization Through Lambda Set Specialization"
                                     (button "Remove Polymorphic Defunctionalization Through Lambda Set Specialization"))))
                               (context-menu :items ("Play" "Remove from Queue")
                                 (hstack :views 6
                                   (text "▶" :color secondary-label :design monospaced-digits)
                                   (text "clicks")
                                   (spacer)
                                   (text "lyrics as text" :color secondary-label :text-style caption1)
                                   (tooltip "Play clicks"
                                     (button "Play clicks"))
                                   (tooltip "Remove clicks"
                                     (button "Remove clicks"))))))))
                       (status-text "Read the words of verses.txt." :color secondary-label :text-style callout)
                       (shortcut)
                       (shortcut)))))))
