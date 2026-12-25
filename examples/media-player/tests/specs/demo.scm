; Let the title settle before Play. Render the song offline so the demo
; works on a silent Mac. Each wait holds a view long enough to read it.
(demo "Music"
  (setup (audio-clock manual))
  (steps
    (await-work)
    (frame)
    (wait 800)
    (click (button "Play"))
    (toggle (checkbox "Lyrics"))
    (render 8000) (frame 100) (wait 500)
    (render 500) (frame 100) (wait 500)
    (render 500) (frame 100) (wait 500)
    ; Follow the same beats through a second preset.
    (select (list-row "Spectrum Bars"))
    (render 250) (frame 100) (wait 250)
    (render 250) (frame 100) (wait 250)
    (render 250) (frame 100) (wait 250)
    (render 250) (frame 100) (wait 250)
    (select (list-row "Scope"))
    (render 500) (frame 100) (wait 500)
    (render 500) (frame 100) (wait 500)
    (click (button "Pause")) (frame) (wait 1200)))
