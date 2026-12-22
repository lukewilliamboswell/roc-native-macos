; Levels stay on while playback is paused. The worker that measures them
; sleeps until there is something to measure again.
(test "paused"
  (setup
    (audio-clock manual))
  (steps
    (toggle (checkbox "Measure levels"))
    (files "tests/fixtures/clicks.wav")
    (await-work)
    (click (button "Play"))
    ; 200 ms are ten renders of 1,024 frames at most, and each queues one chunk.
    (render 200)
    (expect-work (analysis-wake >= 1) (analysis-wake <= 10))
    (click (button "Pause"))
    (expect-work (analysis-wake = 0))
    (render 500)
    (expect-work (analysis-wake = 0))
    (wait 200)
    (expect-work (analysis-wake = 0))
    (expect-audio-status :state "Paused" :position 200 :duration 1000 :track 1 :ended 0 :analysis true)
    (click (button "Resume"))
    (render 100)
    (expect-work (analysis-wake >= 1) (analysis-wake <= 5))))
