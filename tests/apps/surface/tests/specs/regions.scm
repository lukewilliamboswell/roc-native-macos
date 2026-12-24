; Three real AppKit images expose the same data as the visible bars.
(test "regions"
  (steps
    (choose (segmented "Surface mode") "Chart")
    (window-size 600 340)
    (expect-visible (surface "Library visits"))
    (expect-accessible (surface "Library visits") :role group :label "Library visits" :help "180 visits in total")
    (expect-dump (window :width 600 :height 318
                   (vstack :views 1
                     (vstack :views 6
                       (segmented :items ("Scope" "Echo" "Bands" "Shaders" "Gallery" "Chart") :selected "Chart")
                       (surface "Library visits" :width 560 :height 160 :pacing on-demand :regions 3
                         (space :fit 0.0 0.0 300.0 100.0 :scale 1.600 :offset 40.0 0.0)
                         (fill blue 12.0,60.0 88.0,60.0 88.0,100.0 12.0,100.0 close)
                         (fill blue 112.0,40.0 188.0,40.0 188.0,100.0 112.0,100.0 close)
                         (fill blue 212.0,20.0 288.0,20.0 288.0,100.0 212.0,100.0 close)
                         (text "Monday" adaptive:ffffff:ffffff 11.0 50.0,100.0 :anchor bottom :max-width 76.0)
                         (text "Tuesday" adaptive:ffffff:ffffff 11.0 150.0,100.0 :anchor bottom :max-width 76.0)
                         (text "Wednesday" adaptive:ffffff:ffffff 11.0 250.0,100.0 :anchor bottom :max-width 76.0))
                       (text "Monday 40 · Tuesday 60 · Wednesday 80")
                       (text "560 by 160 points")
                       (checkbox "Next week" :checked #f)
                       (shortcut)))))
    (expect-accessibility (window "surface" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (radio-group "Surface mode"
                                (radio-button "Scope" :value 0)
                                (radio-button "Echo" :value 0)
                                (radio-button "Bands" :value 0)
                                (radio-button "Shaders" :value 0)
                                (radio-button "Gallery" :value 0)
                                (radio-button "Chart" :value 1))
                              (group "Library visits" :help "180 visits in total" :enabled #f
                                (image "Monday" :value "40")
                                (image "Tuesday" :value "60")
                                (image "Wednesday" :value "80"))
                              (static-text :value "Monday 40 · Tuesday 60 · Wednesday 80")
                              (static-text :value "560 by 160 points")
                              (check-box "Next week" :value 0))))
    (toggle (checkbox "Next week"))
    (expect-accessible (surface "Library visits") :role group :label "Library visits" :help "150 visits in total")
    (expect-accessibility (window "surface" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (radio-group "Surface mode"
                                (radio-button "Scope" :value 0)
                                (radio-button "Echo" :value 0)
                                (radio-button "Bands" :value 0)
                                (radio-button "Shaders" :value 0)
                                (radio-button "Gallery" :value 0)
                                (radio-button "Chart" :value 1))
                              (group "Library visits" :help "150 visits in total" :enabled #f
                                (image "Monday" :value "40")
                                (image "Tuesday" :value "30")
                                (image "Wednesday" :value "80"))
                              (static-text :value "Monday 40 · Tuesday 30 · Wednesday 80")
                              (static-text :value "560 by 160 points")
                              (check-box "Next week" :value 1)
                              (static-text :value "next week"))))))
