; Record the native accessibility hierarchy of each builders screen.
(test "accessibility"
  (steps
    (expect-accessibility (window "Roc" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (image "square.grid.2x2.fill")
                              (static-text :value "Gallery")
                              (static-text :value "Controls, typography, colors, and shortcuts")
                              (radio-group
                                (radio-button "Controls" :value 1)
                                (radio-button "Text" :value 0)
                                (radio-button "Styles" :value 0)
                                (radio-button "Shortcuts" :value 0)
                                (radio-button "Locators" :value 0)
                                (radio-button "Panes" :value 0)
                                (radio-button "Focus" :value 0)
                                (radio-button "Media" :value 0)
                                (radio-button "Forms" :value 0)
                                (radio-button "Scroll" :value 0))
                              (static-text :value "CHOICE")
                              (image "leaf.fill")
                              (static-text :value "Fruit")
                              (pop-up-button :value "Apple")
                              (static-text :value "You picked Apple")
                              (static-text :value "LEVEL")
                              (image "speaker.wave.2.fill")
                              (slider :value 40
                                (value-indicator :value 40 :enabled #f))
                              (static-text :value "40")
                              (progress-indicator :value 0.4 :enabled #f)
                              (static-text :value "RANGES")
                              (static-text :value "Gain")
                              (slider :value -6
                                (value-indicator :value -6 :enabled #f))
                              (static-text :value "-6")
                              (static-text :value "Zoom")
                              (slider :value 200
                                (value-indicator :value 200 :enabled #f))
                              (static-text :value "200")
                              (static-text :value "ACTIVITY")
                              (check-box "Working" :value 0)
                              (busy-indicator :value 0 :enabled #f))))
    (choose "Text")
    (expect-accessible (text-area) :role text-area :value "")
    (expect-accessibility (window "Roc" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (image "square.grid.2x2.fill")
                              (static-text :value "Gallery")
                              (static-text :value "Controls, typography, colors, and shortcuts")
                              (radio-group
                                (radio-button "Controls" :value 0)
                                (radio-button "Text" :value 1)
                                (radio-button "Styles" :value 0)
                                (radio-button "Shortcuts" :value 0)
                                (radio-button "Locators" :value 0)
                                (radio-button "Panes" :value 0)
                                (radio-button "Focus" :value 0)
                                (radio-button "Media" :value 0)
                                (radio-button "Forms" :value 0)
                                (radio-button "Scroll" :value 0))
                              (static-text :value "NOTES")
                              (scroll-area :enabled #f
                                (text-area :value "" :enabled #f)
                                (scroll-bar :value 0 :enabled #f))
                              (static-text :value "1 lines, 0 bytes")
                              (check-box "Enable fields" :value 1)
                              (text-field "Password")
                              (text-field "Find cities" :value "")
                              (combo-box "City" :value "")
                              (static-text :value "City: ")
                              (static-text :value "Edits: 0 · Submissions: 0"))))
    (choose "Styles")
    (expect-accessibility (window "Roc" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (image "square.grid.2x2.fill")
                              (static-text :value "Gallery")
                              (static-text :value "Controls, typography, colors, and shortcuts")
                              (radio-group
                                (radio-button "Controls" :value 0)
                                (radio-button "Text" :value 0)
                                (radio-button "Styles" :value 1)
                                (radio-button "Shortcuts" :value 0)
                                (radio-button "Locators" :value 0)
                                (radio-button "Panes" :value 0)
                                (radio-button "Focus" :value 0)
                                (radio-button "Media" :value 0)
                                (radio-button "Forms" :value 0)
                                (radio-button "Scroll" :value 0))
                              (static-text :value "TEXT STYLES")
                              (static-text :value "Large Title")
                              (static-text :value "Title 1")
                              (static-text :value "Headline")
                              (static-text :value "Body, the default")
                              (static-text :value "Caption, in the secondary label colour")
                              (static-text :value "Monospaced 0123456789")
                              (static-text :value "COLOURS")
                              (static-text :value "Point at a colour to name it"))))
    (choose "Shortcuts")
    (expect-accessible (list 1) :role table :selected false)
    (expect-accessible (list 2) :role table)
    (expect-accessible (image "Sample artwork") :role image :label "Sample artwork")
    (expect-accessible (surface "Sample drawing") :role image :label "Sample drawing")
    (expect-accessible (button "Count from form") :role button :label "Count from form")
    (click (button "Count from form"))
    (select (list-row "Count a press"))
    (expect-visible (text "2"))
    (expect-accessibility (window "Roc" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (image "square.grid.2x2.fill")
                              (static-text :value "Gallery")
                              (static-text :value "Controls, typography, colors, and shortcuts")
                              (radio-group
                                (radio-button "Controls" :value 0)
                                (radio-button "Text" :value 0)
                                (radio-button "Styles" :value 0)
                                (radio-button "Shortcuts" :value 1)
                                (radio-button "Locators" :value 0)
                                (radio-button "Panes" :value 0)
                                (radio-button "Focus" :value 0)
                                (radio-button "Media" :value 0)
                                (radio-button "Forms" :value 0)
                                (radio-button "Scroll" :value 0))
                              (static-text :value "SHORTCUTS")
                              (static-text :value "2")
                              (image "command")
                              (static-text :value "Command-N counts a press, Command-K resets it.")
                              (scroll-area :enabled #f
                                (table :rows 2
                                  (unknown :enabled #f
                                    (static-text :value "Count a press"))
                                  (unknown :enabled #f
                                    (static-text :value "Reset the count"))))
                              (button "Reset Count…")
                              (static-text :value "ACCESSIBLE CONTENT")
                              (scroll-area :enabled #f
                                (image "Sample artwork" :enabled #f)
                                (image "Sample drawing" :enabled #f)
                                (static-text :value "Drawing caption")
                                (button "Count from form")
                                (scroll-area :enabled #f
                                  (table :rows 2
                                    (unknown :enabled #f
                                      (static-text :value "First sample"))
                                    (unknown :enabled #f
                                      (static-text :value "Second sample")))
                                  (scroll-bar :value 0
                                    (value-indicator :value 0 :enabled #f)
                                    (button :enabled #f)
                                    (button :enabled #f)
                                    (button :enabled #f)
                                    (button :enabled #f)))))))
    (choose "Locators")
    (expect-accessible (link "Licence") :role link :label "Licence")
    (expect-accessible (button "Help") :role button :label "Help")
    (expect-accessible (disclosure "Details") :role disclosure-triangle :label "Details" :value "0")
    (expect-accessible (disclosure "Locked details") :role disclosure-triangle :label "Locked details" :value "0" :enabled false)
    (expect-accessibility (window "Roc" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (image "square.grid.2x2.fill")
                              (static-text :value "Gallery")
                              (static-text :value "Controls, typography, colors, and shortcuts")
                              (radio-group
                                (radio-button "Controls" :value 0)
                                (radio-button "Text" :value 0)
                                (radio-button "Styles" :value 0)
                                (radio-button "Shortcuts" :value 0)
                                (radio-button "Locators" :value 1)
                                (radio-button "Panes" :value 0)
                                (radio-button "Focus" :value 0)
                                (radio-button "Media" :value 0)
                                (radio-button "Forms" :value 0)
                                (radio-button "Scroll" :value 0))
                              (pop-up-button :value "Apple" :enabled #f)
                              (pop-up-button :value "Apple")
                              (radio-group :enabled #f
                                (radio-button "Locked" :value 1 :enabled #f))
                              (image "leaf.fill")
                              (button "Locked button" :enabled #f)
                              (check-box "Locked check" :value 0 :enabled #f)
                              (text-field :value "" :enabled #f)
                              (slider :value 0 :enabled #f
                                (value-indicator :value 0 :enabled #f))
                              (slider :value 0 :enabled #f
                                (value-indicator :value 0 :enabled #f))
                              (slider :value 0 :enabled #f
                                (value-indicator :value 0 :enabled #f))
                              (slider :value 0 :enabled #f
                                (value-indicator :value 0 :enabled #f))
                              (slider :value 0 :enabled #f
                                (value-indicator :value 0 :enabled #f))
                              (slider :value 40
                                (value-indicator :value 40 :enabled #f))
                              (progress-indicator :value 0.4 :enabled #f)
                              (progress-indicator :value 1 :enabled #f)
                              (button "Open first")
                              (button "Open\ńSecond\t́")
                              (static-text :value "Drop first")
                              (static-text :value "Drop second")
                              (link "Licence")
                              (link "Unavailable" :enabled #f)
                              (button "Help")
                              (disclosure-triangle "Details" :value 0)
                              (static-text :value "Details")
                              (disclosure-triangle "Locked details" :value 0 :enabled #f)
                              (static-text :value "Locked details")
                              (group :enabled #f)
                              (static-text :value "No files yet")
                              (scroll-area :enabled #f
                                (table :rows 24
                                  (unknown :enabled #f
                                    (static-text :value "First row 0"))
                                  (unknown :enabled #f
                                    (static-text :value "First row 1"))
                                  (unknown :enabled #f
                                    (static-text :value "First row 2"))
                                  (more))
                                (scroll-bar :value 0
                                  (value-indicator :value 0 :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)))
                              (scroll-area :enabled #f
                                (table :rows 24
                                  (unknown :enabled #f
                                    (static-text :value "Second row 0"))
                                  (unknown :enabled #f
                                    (static-text :value "Second row 1"))
                                  (unknown :enabled #f
                                    (static-text :value "Second row 2"))
                                  (more))
                                (scroll-bar :value 0
                                  (value-indicator :value 0 :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)
                                  (button :enabled #f)))
                              (button "Above")
                              (button "Below")
                              (button "Leading")
                              (button "Trailing"))))))
