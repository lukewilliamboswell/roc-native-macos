; The picture switches between its vector and bitmap assets.
(test "switch"
  (steps
    (expect-dump (window :width 360 :height 353
                   (vstack :views 1
                     (vstack :views 5
                       (box :fill adaptive:e8edf6:263246
                         (asset-image icon.png :pixels 1024x1024 :width 144 :height 116 :label "The chosen image"))
                       (text "About" :text-style title1 :weight semibold)
                       (text "Version 1.0" :color secondary-label :text-style callout)
                       (segmented :items ("Bitmap" "Vector" "File") :selected "Bitmap")
                       (hstack :views 2
                         (asset-image mark.pdf :pixels 160x160 :width 14 :height 14)
                         (text "Images from assets/, beside src/" :color tertiary-label :text-style caption1))))))
    (expect-accessible (image "The chosen image") :role image :label "The chosen image")
    (expect-accessibility (window "assets-fixture" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (image "The chosen image" :enabled #f)
                              (static-text :value "About")
                              (static-text :value "Version 1.0")
                              (radio-group "Image format"
                                (radio-button "Bitmap" :value 1)
                                (radio-button "Vector" :value 0)
                                (radio-button "File" :value 0))
                              (static-text :value "Images from assets/, beside src/"))))
    (expect-tree (image "The chosen image") (asset-image icon.png :pixels 1024x1024 :width _ :height _ :label "The chosen image"))
    (choose "Vector")
    (expect-work (picture-decode = 0))
    (expect-absent (image "The chosen image"))
    (expect-accessibility (window "assets-fixture" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (static-text :value "About")
                              (static-text :value "Version 1.0")
                              (radio-group "Image format"
                                (radio-button "Bitmap" :value 0)
                                (radio-button "Vector" :value 1)
                                (radio-button "File" :value 0))
                              (static-text :value "Images from assets/, beside src/"))))
    (expect-tree (image 1) (asset-image mark.pdf :pixels 160x160 :width _ :height _))
    (expect-dump (window :width 360 :height 353
                   (vstack :views 1
                     (vstack :views 5
                       (box :fill adaptive:e8edf6:263246
                         (asset-image mark.pdf :pixels 160x160 :width 128 :height 116))
                       (text "About" :text-style title1 :weight semibold)
                       (text "Version 1.0" :color secondary-label :text-style callout)
                       (segmented :items ("Bitmap" "Vector" "File") :selected "Vector")
                       (hstack :views 2
                         (asset-image mark.pdf :pixels 160x160 :width 14 :height 14)
                         (text "Images from assets/, beside src/" :color tertiary-label :text-style caption1))))))
    (choose "Bitmap")
    ; The picture is still there from before.
    (expect-work (picture-decode = 0))
    (expect-accessible (image "The chosen image") :role image :label "The chosen image")))
