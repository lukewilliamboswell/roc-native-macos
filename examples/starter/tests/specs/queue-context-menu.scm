; The first track is playing. Run the second track's menu actions from its row.
(test "queue context menu"
  (setup (audio-clock manual))
  (steps
    (drop "tests/fixtures/clicks.wav")
    (await-work)
    (choose (segmented) "Queue")
    (expect-visible (text "Queue · 2 songs of 60"))
    (click (button "Play"))
    (context-menu (button "Play clicks") "Play")
    (await-work)
    (render 500)
    (expect-audio-status :state "Playing" :position 500 :duration 22000 :track 2)
    (context-menu (button "Remove clicks") "Remove from Queue")
    (await-work)
    (expect-visible (text "Queue · 1 song of 60"))
    (expect-absent (button "Remove clicks"))
    (expect-audio-status :state "Playing" :track 3)))
