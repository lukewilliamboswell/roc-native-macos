; Record the native accessibility hierarchy of each builders screen.
(test "accessibility"
  (steps
    (expect-accessible (segmented "Gallery section") :role radio-group :label "Gallery section")
    (expect-accessible (dropdown "Fruit") :role pop-up-button :label "Fruit")
    (expect-accessible (slider "Level") :role slider :label "Level")
    (expect-accessible (progress "Level progress") :role progress-indicator :label "Level progress")
    (toggle (checkbox "Working"))
    (expect-accessible (spinner "Working activity") :role busy-indicator :label "Working activity")
    (toggle (checkbox "Working"))
    (expect-accessibility (window "builders" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (static-text :value "Gallery")
                              (static-text :value "Controls, typography, colors, and shortcuts")
                              (radio-group "Gallery section"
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
                              (static-text :value "Fruit")
                              (pop-up-button "Fruit" :value "Apple")
                              (static-text :value "You picked Apple")
                              (static-text :value "LEVEL")
                              (slider "Level" :value 40
                                (value-indicator :value 40 :enabled #f))
                              (static-text :value "40")
                              (progress-indicator "Level progress" :value 0.4 :enabled #f)
                              (static-text :value "RANGES")
                              (static-text :value "Gain")
                              (slider "Gain" :value -6
                                (value-indicator :value -6 :enabled #f))
                              (static-text :value "-6")
                              (static-text :value "Zoom")
                              (slider "Zoom" :value 200
                                (value-indicator :value 200 :enabled #f))
                              (static-text :value "200")
                              (static-text :value "ACTIVITY")
                              (check-box "Working" :value 0))))
    (choose "Text")
    (expect-accessible (text-area "Notes") :role text-area :label "Notes" :value "")
    (expect-accessibility (window "builders" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (static-text :value "Gallery")
                              (static-text :value "Controls, typography, colors, and shortcuts")
                              (radio-group "Gallery section"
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
                                (text-area "Notes" :value "" :enabled #f)
                                (scroll-bar :value 0 :enabled #f))
                              (static-text :value "1 lines, 0 bytes")
                              (check-box "Enable fields" :value 1)
                              (text-field "Password")
                              (text-field "Find cities" :value "")
                              (combo-box "City" :value "")
                              (static-text :value "City: ")
                              (static-text :value "Edits: 0 · Submissions: 0"))))
    (choose "Styles")
    (expect-accessibility (window "builders" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (static-text :value "Gallery")
                              (static-text :value "Controls, typography, colors, and shortcuts")
                              (radio-group "Gallery section"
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
    (expect-accessible (list "Keyboard shortcuts") :role table :label "Keyboard shortcuts" :selected false)
    (expect-accessible (list "Sample items") :role table :label "Sample items")
    (expect-accessible (image "Sample artwork") :role image :label "Sample artwork")
    (expect-accessible (surface "Sample drawing") :role image :label "Sample drawing")
    (expect-accessible (button "Count from form") :role button :label "Count from form")
    (click (button "Count from form"))
    (select (list-row "Count a press"))
    (expect-visible (text "2"))
    (expect-accessible (image "Repeated shortcut") :role image :label "Repeated shortcut")
    (expect-accessibility (window "builders" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (static-text :value "Gallery")
                              (static-text :value "Controls, typography, colors, and shortcuts")
                              (radio-group "Gallery section"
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
                              (image "Repeated shortcut")
                              (static-text :value "Command-N counts a press, Command-K resets it.")
                              (scroll-area :enabled #f
                                (table "Keyboard shortcuts" :rows 2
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
                                  (table "Sample items" :rows 2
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
    (expect-accessible (text-field "Locked input") :role text-field :label "Locked input")
    (expect-accessible (segmented "Locked mode") :role radio-group :label "Locked mode")
    (expect-accessible (link "Licence") :role link :label "Licence")
    (expect-accessible (button "Help") :role button :label "Help")
    (expect-accessible (disclosure "Details") :role disclosure-triangle :label "Details" :value "0")
    (expect-accessible (disclosure "Locked details") :role disclosure-triangle :label "Locked details" :value "0" :enabled false)
    (expect-accessibility (window "builders" :enabled #f :focused #t
                            (scroll-area :enabled #f
                              (static-text :value "Gallery")
                              (static-text :value "Controls, typography, colors, and shortcuts")
                              (radio-group "Gallery section"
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
                              (pop-up-button "Locked fruit" :value "Apple" :enabled #f)
                              (pop-up-button "Second fruit" :value "Apple")
                              (radio-group "Locked mode" :enabled #f
                                (radio-button "Locked" :value 1 :enabled #f))
                              (button "Locked button" :enabled #f)
                              (check-box "Locked check" :value 0 :enabled #f)
                              (text-field "Locked input" :value "" :enabled #f)
                              (slider "Locked level" :value 0 :enabled #f
                                (value-indicator :value 0 :enabled #f))
                              (slider "Locked level" :value 0 :enabled #f
                                (value-indicator :value 0 :enabled #f))
                              (slider "Locked level" :value 0 :enabled #f
                                (value-indicator :value 0 :enabled #f))
                              (slider "Locked level" :value 0 :enabled #f
                                (value-indicator :value 0 :enabled #f))
                              (slider "Locked level" :value 0 :enabled #f
                                (value-indicator :value 0 :enabled #f))
                              (slider "Locator level" :value 40
                                (value-indicator :value 40 :enabled #f))
                              (progress-indicator "Locator progress" :value 0.4 :enabled #f)
                              (progress-indicator "Large integer progress" :value 1 :enabled #f)
                              (progress-indicator "Loaded items" :value 0.375 :enabled #f)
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
                                (table "First rows" :rows 24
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
                                (table "Second rows" :rows 24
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
