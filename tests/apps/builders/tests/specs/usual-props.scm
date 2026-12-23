; A builder doesn't send a prop that is the usual one. AppKit then tells the same
; about each view as when it is sent. ElementKindTests compares how they look.
(test "a usual prop is the same sent and left out"
  (setup
    (local-storage "gallery-page" "usual-props"))
  (steps
    (expect-accessibility (window "builders" :enabled #f
                            (scroll-area :enabled #f
                              (check-box "Send every prop" :value 0)
                              (static-text :value "Large when sent")
                              (group "Samples" :enabled #f
                                (static-text :value "Plain text")
                                (static-text :value "In a box")
                                (button "Press")
                                (link "Follow")
                                (check-box "Check" :value 0)
                                (button "Switch" :value 0)
                                (text-field "Field" :value "" :focused #t)
                                (text-field "Search" :value "")
                                (pop-up-button "Choice" :value "One")
                                (slider "Slider" :value 3
                                  (value-indicator :value 3 :enabled #f))
                                (incrementor "Stepper" :value 3
                                  (button :enabled #f)
                                  (button :enabled #f))
                                (date-time-area "Date" :value "2028-02-29"
                                  (incrementor :value 0.5
                                    (button :enabled #f)
                                    (button :enabled #f)))
                                (static-text :value "Samples")))))
    (toggle (checkbox "Send every prop"))
    ; The page did send the props.
    (expect-tree (text "Large when sent") (text "Large when sent" :font-size 24))
    (expect-accessibility (window "builders" :enabled #f
                            (scroll-area :enabled #f
                              (check-box "Send every prop" :value 1 :focused #t)
                              (static-text :value "Large when sent")
                              (group "Samples" :enabled #f
                                (static-text :value "Plain text")
                                (static-text :value "In a box")
                                (button "Press")
                                (link "Follow")
                                (check-box "Check" :value 0)
                                (button "Switch" :value 0)
                                (text-field "Field" :value "")
                                (text-field "Search" :value "")
                                (pop-up-button "Choice" :value "One")
                                (slider "Slider" :value 3
                                  (value-indicator :value 3 :enabled #f))
                                (incrementor "Stepper" :value 3
                                  (button :enabled #f)
                                  (button :enabled #f))
                                (date-time-area "Date" :value "2028-02-29"
                                  (incrementor :value 0.5
                                    (button :enabled #f)
                                    (button :enabled #f)))
                                (static-text :value "Samples")))))
    (toggle (checkbox "Send every prop"))
    (expect-tree (text "Large when sent") (text "Large when sent"))
    (expect-accessibility (window "builders" :enabled #f
                            (scroll-area :enabled #f
                              (check-box "Send every prop" :value 0 :focused #t)
                              (static-text :value "Large when sent")
                              (group "Samples" :enabled #f
                                (static-text :value "Plain text")
                                (static-text :value "In a box")
                                (button "Press")
                                (link "Follow")
                                (check-box "Check" :value 0)
                                (button "Switch" :value 0)
                                (text-field "Field" :value "")
                                (text-field "Search" :value "")
                                (pop-up-button "Choice" :value "One")
                                (slider "Slider" :value 3
                                  (value-indicator :value 3 :enabled #f))
                                (incrementor "Stepper" :value 3
                                  (button :enabled #f)
                                  (button :enabled #f))
                                (date-time-area "Date" :value "2028-02-29"
                                  (incrementor :value 0.5
                                    (button :enabled #f)
                                    (button :enabled #f)))
                                (static-text :value "Samples")))))))
