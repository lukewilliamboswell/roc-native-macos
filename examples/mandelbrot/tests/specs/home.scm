; Two worker threads draw the preview and sharpen it in two passes.
(test "home"
  (setup (worker-pool 2))
  (steps
    (expect-announcements 0)
    (await-work)
    (expect-announcement 1 "Drawn in 3 passes and 0 ms of work")
    (expect-announcements 1)
    (expect-workers :limit 2 :running 0 :queued 0 :answered 6 :lost 0)
    (expect-accessibility (window "Mandelbrot" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (image "Mandelbrot set, layer 1 of 5" :enabled #f)
                              (image "Mandelbrot set, layer 2 of 5" :enabled #f)
                              (image "Mandelbrot set, layer 3 of 5" :enabled #f)
                              (image "Mandelbrot set, layer 4 of 5" :enabled #f)
                              (image "Mandelbrot set, layer 5 of 5" :enabled #f)
                              (button "Zoom In")
                              (button "Zoom Out")
                              (static-text :value "Detail")
                              (radio-group "Iteration limit"
                                (radio-button "100" :value 0)
                                (radio-button "250" :value 1)
                                (radio-button "600" :value 0)
                                (radio-button "1200" :value 0))
                              (static-text :value "Places")
                              (pop-up-button "Saved location" :value "Home")
                              (static-text :value "Centre -0.65, 0   ·   1×")
                              (static-text :value "Drawn in 3 passes and 0 ms of work"))))
    (expect-accessible (surface "Mandelbrot set, layer 1 of 5") :role image :label "Mandelbrot set, layer 1 of 5")
    (expect-probe (surface "Mandelbrot set, layer 1 of 5") 5 5 :r 13 :g 27 :b 40)
    ; x=830 is outside the original 640-point viewport. The top
    ; letterbox and both sides of the first seam check the shared fit.
    ; The settled 901 by 634 surface puts that seam between y=63 and y=64.
    (window-size 901 701)
    (expect-probe (surface "Mandelbrot set, layer 1 of 5") 830 5 :r 4 :g 7 :b 13 :a 100)
    (expect-probe (surface "Mandelbrot set, layer 1 of 5") 830 63 :r 14 :g 35 :b 46 :a 100)
    (expect-probe (surface "Mandelbrot set, layer 2 of 5") 830 64 :r 14 :g 35 :b 46 :a 100)
    (expect-visible (text "Drawn in 3 passes and 0 ms of work"))
    (expect-text (dropdown) "Home")
    (expect-text (segmented) "250")
    (expect-absent (progress))))
