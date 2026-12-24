; The Shortcuts page can select a row and update its count and layout.
(test "shortcuts"
  (steps
    (choose "Shortcuts")
    (expect-accessible (image "Command key") :role image :label "Command key")
    (expect-tree (image "Command key") (image command :label "Command key"))
    (expect-visible (text "0"))
    (select (list-row "Count a press"))
    (expect-visible (text "1"))
    (expect-absent (image "Command key"))
    (expect-accessibility (window "builders" :enabled #f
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
                              (static-text :value "1")
                              (static-text :value "Command-N counts a press, Command-K resets it.")
                              (scroll-area :enabled #f
                                (table "Keyboard shortcuts" :focused #t :rows 2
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
    (select (list-row "Reset the count"))
    (expect-accessible (image "Command key") :role image :label "Command key")
    (expect-visible (text "0"))
    (press "cmd+n" :heard true)
    (expect-visible (text "1"))
    (press "cmd+k" :heard true)
    (expect-visible (text "0"))))
