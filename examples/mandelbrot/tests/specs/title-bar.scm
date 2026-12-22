(test "the dark plot reaches the title bar without covering the controls"
  (setup (worker-pool 2))
  (expect-jobs :cancelled 20)
  (steps
    (hold-worker-replies)
    (click (button "Zoom In"))
    (window-size 901 701)
    (expect-dump (window :width 901 :height 701 :scheme dark :title-bar over-content :title "Mandelbrot"
                   (vstack :views 1
                     (vstack :views 4
                       (overlay :vertical fill
                         (overlay :vertical fill
                           (overlay :vertical fill
                             (overlay :vertical fill
                               (surface "Mandelbrot set, layer 1 of 5" :width 901 :height 629 :top-offset 0 :pacing on-demand
                                 (space :fit 320.0 200.0 :scale 2.816 :offset 0.0 32.9))
                               (surface "Mandelbrot set, layer 2 of 5" :width 901 :height 629 :top-offset 0 :pacing on-demand
                                 (space :fit 320.0 200.0 :scale 2.816 :offset 0.0 32.9)))
                             (surface "Mandelbrot set, layer 3 of 5" :width 901 :height 629 :top-offset 0 :pacing on-demand
                               (space :fit 320.0 200.0 :scale 2.816 :offset 0.0 32.9)))
                           (surface "Mandelbrot set, layer 4 of 5" :width 901 :height 629 :top-offset 0 :pacing on-demand
                             (space :fit 320.0 200.0 :scale 2.816 :offset 0.0 32.9)))
                         (surface "Mandelbrot set, layer 5 of 5" :width 901 :height 629 :top-offset 0 :pacing on-demand
                           (space :fit 320.0 200.0 :scale 2.816 :offset 0.0 32.9)))
                       (hstack :views 7
                         (button "Zoom In")
                         (button "Zoom Out")
                         (spacer)
                         (text "Detail" :color secondary-label)
                         (segmented :items ("100" "250" "600" "1200") :selected "250")
                         (text "Places" :color secondary-label)
                         (dropdown "" :items ("Home" "Seahorse Valley" "Elephant Valley" "Triple Spiral" "Mini-brot" "Antenna")))
                       (hstack :views 4
                         (text "Centre -0.65, 0   ·   2×" :color secondary-label :design monospaced-digits :text-style caption1)
                         (spacer)
                         (progress "Render progress" 0/20)
                         (status-text "Drawing preview…" :design monospaced-digits :text-style caption1))
                       (shortcut)))))
    (await-work)
    (expect-visible (button "Zoom Out"))
    (expect-visible (text "Centre -0.65, 0   ·   2×"))))
