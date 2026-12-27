; A song in the queue whose file has changed since says so, and the player goes on.
(test "song changed"
  (setup (audio-clock manual))
  (steps
    (scratch-file "tests/fixtures/clicks.wav")
    (drop "tests/fixtures/clicks.wav")
    (await-work)
    (rewrite-scratch "tests/fixtures/clicks.wav" "new text")
    (choose (segmented) "Queue")
    (context-menu (button "Play clicks") "Play")
    (await-work)
    (expect-visible (text "The song could not be played: its file was changed or deleted after you added it. If you still have the file, add it again."))
    (expect-audio-status :state "Idle" :track 2)
    (drop "tests/fixtures/tones-44100.wav")
    (await-work)
    (context-menu (button "Play tones-44100") "Play")
    (await-work)
    (render 200)
    (expect-audio-status :state "Playing" :track 3)))
