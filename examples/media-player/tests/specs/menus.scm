(test "playback menu and lyrics"
  (setup (audio-clock manual))
  (steps
    (drop "tests/fixtures/clicks.wav")
    (menu "Playback" "Next")
    (await-work)
    (expect-audio-status :state "Stopped" :track 2 :duration 22000)
    (menu "View" "Show Lyrics")
    (expect-checked (checkbox "Lyrics") true)
    (expect-menu-bar :contains
      (menu-bar
        (menu "Playback"
          (item "Play")
          (item "Stop")
          (separator)
          (item "Previous")
          (item "Next" :enabled #f))))
    (press "cmd+l" :heard true)
    (expect-checked (checkbox "Lyrics") false)
    (menu "Playback" "Play")
    (render 100)
    (expect-audio-status :state "Playing" :track 2)
    (menu "Playback" "Pause")
    (expect-audio-status :state "Paused" :track 2)
    (menu "Playback" "Previous")
    (await-work)
    (expect-audio-status :state "Stopped" :track 3)))
