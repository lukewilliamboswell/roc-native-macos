(test "navigate a grid and let the app refuse selection"
  (setup (local-storage "gallery-page" "tiles"))
  (steps
    (expect-accessible (tiles "Trees") :label "Trees" :role list)
    (expect-accessible (tile "Oak") :role cell :label "Oak" :selected true)
    (expect-accessibility (window "builders" :enabled #f
                            (scroll-area :enabled #f
                              (scroll-area :enabled #f
                                (list "Trees" :focused #t
                                  (cell "Oak" :selected #t
                                    (static-text :value "Oak"))
                                  (cell "Elm"
                                    (static-text :value "Elm"))
                                  (cell "Ash"
                                    (static-text :value "Ash"))
                                  (cell "Fir"
                                    (static-text :value "Fir"))
                                  (cell "Yew"
                                    (static-text :value "Yew"))
                                  (cell "Pine"
                                    (static-text :value "Pine"))))
                              (static-text :value "Ready"))))
    (expect-tab-order (tiles 1))
    (expect-selected (tile 1) true)
    (focus (tiles "Trees"))
    (expect-focused (tiles 1))
    (press "ArrowRight")
    (expect-selected (tile "Elm") true)
    (expect-accessible (tile "Oak") :role cell :label "Oak" :selected false)
    (expect-accessible (tile "Elm") :role cell :label "Elm" :selected true)
    (press "ArrowDown")
    (expect-selected (within (tiles "Trees") (tile 5)) true)
    (press "Enter")
    (expect-visible (text "Opened Yew"))
    (press "Backspace" :heard true)
    (expect-visible (text "Delete Yew"))
    (select (tile "Pine"))
    (expect-visible (text "Refused"))
    (expect-selected (tile 5) true)
    (expect-selected (tile 6) false)
    (select (tile 3))
    (expect-selected (tile "Ash") true)
    (activate (tile "Ash"))
    (expect-visible (text "Opened Ash"))
    (deselect)
    (expect-visible (text "Cleared"))
    (expect-selected (tile 3) false)))
