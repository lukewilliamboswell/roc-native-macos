; A click near a corner and a zoom out show what is outside the old picture. No layer
; has marks there yet, so the backdrop under them shows its own: two rings around the set,
; and not the one colour of an empty background.
(test "sides"
  (setup (worker-pool 2))
  (steps
    (await-work)
    (hold-answers)
    (drag (surface "Mandelbrot set") 600 360 600 360)
    (expect-visible (text "Drawing preview…"))
    (expect-probe (surface "Mandelbrot set") 420 100 :a 0)
    (expect-probe (surface "" 1) 420 100 :r 14 :g 35 :b 46 :a 100)
    (expect-probe (surface "" 1) 60 285 :r 13 :g 44 :b 51 :a 100)
    (await-work)
    (menu "View" "Home")
    (await-work)
    (hold-answers)
    (click (button "Zoom Out"))
    (expect-visible (text "Drawing preview…"))
    (expect-probe (surface "" 1) 370 60 :r 14 :g 35 :b 46 :a 100)
    (expect-probe (surface "" 1) 370 340 :r 14 :g 35 :b 46 :a 100)
    ; The joins of a picture that is shrunk let a little of the backdrop through. It has
    ; the colour of the picture there.
    (expect-probe (surface "" 1) 460 200 :r 13 :g 44 :b 51 :a 100)
    (await-work)))
