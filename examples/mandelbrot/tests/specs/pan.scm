; A pan moves the picture in its own turn, before any band of the new view is there,
; and draws no mark for it on the main thread. The part that comes into sight shows the
; background until all of its preview has come.
(test "pan"
  (setup (worker-pool 2))
  (steps
    (await-work)
    (expect-probe (surface "Mandelbrot set, layer 1 of 5") 589 19 :r 14 :g 35 :b 46 :a 100)
    (hold-answers)
    (press "ArrowRight" :heard true)
    (expect-work (roc-turn = 1) (mark-draw = 0))
    ; An eighth of the picture is 80 points.
    (expect-probe (surface "Mandelbrot set, layer 1 of 5") 509 19 :r 14 :g 35 :b 46 :a 100)
    (expect-probe (surface "Mandelbrot set, layer 5 of 5") 600 190 :a 0)
    (expect-visible (text "Drawing preview…"))
    (await-work)
    (expect-probe (surface "Mandelbrot set, layer 5 of 5") 600 190 :a 100)
    (expect-visible (text "Drawn in 3 passes and 0 ms of work"))))
