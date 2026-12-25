(test "the dark plot reaches the title bar without covering the controls"
  (setup (worker-pool 2) (hold-answers))
  (expect-jobs :cancelled 7)
  (steps
    (click (button "Zoom In"))
    (window-size 901 701)
    (expect-dump (window :width 901 :height 701 :scheme dark :title-bar over-content :title "Mandelbrot"
                   (vstack :views 1
                     (vstack :views 4
                       (overlay :vertical fill
                         (overlay :vertical fill
                           (overlay :vertical fill
                             (overlay :vertical fill
                               (overlay :vertical fill
                                 (surface "" :width 901 :height 629 :top-offset 0 :pacing on-demand
                                   (space :fit 120.0 75.0 80.0 50.0 :scale 11.263 :offset -1351.5 -811.8))
                                 (surface "" :width 901 :height 629 :top-offset 0 :pacing on-demand
                                   (space :fit 80.0 50.0 160.0 100.0 :scale 5.631 :offset -450.5 -248.6)))
                               (surface "" :width 901 :height 629 :top-offset 0 :pacing on-demand
                                 (space :fit 80.0 50.0 160.0 100.0 :scale 5.631 :offset -450.5 -248.6)))
                             (surface "" :width 901 :height 629 :top-offset 0 :pacing on-demand
                               (space :fit 80.0 50.0 160.0 100.0 :scale 5.631 :offset -450.5 -248.6)))
                           (surface "" :width 901 :height 629 :top-offset 0 :pacing on-demand
                             (space :fit 80.0 50.0 160.0 100.0 :scale 5.631 :offset -450.5 -248.6)))
                         (surface "Mandelbrot set" :width 901 :height 629 :top-offset 0 :pacing on-demand
                           (space :fit 80.0 50.0 160.0 100.0 :scale 5.631 :offset -450.5 -248.6)))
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
                         (progress "Render progress" 0/60)
                         (status-text "Drawing preview…" :design monospaced-digits :text-style caption1))
                       (shortcut)))))
    (await-work)
    (expect-visible (button "Zoom Out"))
    (expect-visible (text "Centre -0.65, 0   ·   2×"))))
