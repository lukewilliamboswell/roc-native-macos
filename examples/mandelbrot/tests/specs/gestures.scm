; The hand moves the picture that is there. The workers are asked for new bands once
; the view has rested for 150 ms.
(test "gestures"
  (setup (worker-pool 2))
  (steps
    (await-work)
    (expect-probe (surface "Mandelbrot set, layer 1 of 5") 589 19 :r 14 :g 35 :b 46 :a 100)
    (expect-visible (text "Drawn in 3 passes and 0 ms of work"))
    ; The place under the pointer goes with it: 80 points are an eighth of the picture.
    (drag (surface "Mandelbrot set, layer 5 of 5") 300 100 220 100 10)
    (expect-work (roc-turn = 4) (mark-draw = 0))
    (expect-probe (surface "Mandelbrot set, layer 1 of 5") 509 19 :r 14 :g 35 :b 46 :a 100)
    (expect-visible (text "Centre -0.22500000000000003, 0   ·   1×"))
    (expect-visible (text "Drawn in 3 passes and 0 ms of work"))
    (advance-time 150)
    (expect-visible (text "Drawing preview…"))
    (await-work)
    (expect-visible (text "Drawn in 3 passes and 0 ms of work"))
    ; Two fingers take the picture back.
    (wheel (surface "Mandelbrot set, layer 5 of 5") 300 100 80 0)
    (expect-visible (text "Centre -0.65, 0   ·   1×"))
    (pinch (surface "Mandelbrot set, layer 5 of 5") 320 200 200)
    (expect-visible (text "Centre -0.65, 0   ·   2×"))
    ; A wheel with notches zooms as well.
    (wheel (surface "Mandelbrot set, layer 5 of 5") 320 200 0 -1 :lines)
    (expect-visible (text "Centre -0.65, 0   ·   1.82×"))
    (menu "View" "Home")
    (expect-visible (text "Centre -0.65, 0   ·   1×"))
    (await-work)
    ; A click brings its place to the centre.
    (drag (surface "Mandelbrot set, layer 5 of 5") 400 200 400 200)
    (expect-visible (text "Centre -0.22500000000000003, 0   ·   1×"))
    (advance-time 150)
    (await-work)
    (expect-visible (text "Drawn in 3 passes and 0 ms of work"))))
