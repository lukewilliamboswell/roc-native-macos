(test "form grid rows and keyboard traversal"
  (steps
    (choose (segmented) "Forms")
    (expect-absent (text-field "Company"))
    (expect-tab-order (segmented) (text-field "Name") (text-field "Phone number") (button "Toggle company"))
    (focus (text-field "Phone number"))
    (press "1")
    (click (button "Toggle company"))
    (expect-focused (text-field "Phone number"))
    (press "2")
    (expect-text (text-field "Phone number") "12")
    (expect-tab-order (segmented) (text-field "Name") (text-field "Company") (text-field "Phone number") (button "Toggle company"))
    (expect-accessible (text-field "Company") :role text-field :value "")
    (expect-accessible (button "Toggle company") :role button :label "Toggle company")
    (expect-dump (window :width 560 :height 297
                   (vstack :views 1
                     (vstack :views 4
                       (hstack :views 2
                         (image square.grid.2x2.fill)
                         (vstack :views 2
                           (text "Gallery" :text-style title2 :weight semibold)
                           (text "Controls, typography, colors, and shortcuts" :color secondary-label :text-style caption1)))
                       (vstack :views 2
                         (hstack :views 3
                           (spacer)
                           (segmented :items ("Controls" "Text" "Styles" "Shortcuts" "Locators" "Panes" "Focus" "Media" "Forms" "Scroll") :selected "Forms")
                           (spacer))
                         (vstack :views 4
                           (form-grid :columns (trailing fill) :rows 5 :height 96
                             (form-row
                               (text "Name")
                               (text-field ""))
                             (form-row
                               (text "Company")
                               (text-field ""))
                             (form-row
                               (text "Phone number")
                               (text-field "12"))
                             (form-row
                               (divider))
                             (form-row))
                           (button "Toggle company")
                           (form-grid :columns (leading center trailing) :rows 1 :height 16
                             (form-row
                               (text "Home")
                               (text "Work")
                               (text "Other")))
                           (form-grid :columns (trailing leading) :rows 0 :height 0)))
                       (shortcut)
                       (shortcut)))))
    (focus (text-field "Company"))
    (press "x")
    (expect-text (text-field "Company") "x")
    (click (button "Toggle company"))
    (expect-focused (text-field "Phone number"))
    (expect-absent (text-field "Company"))
    (expect-tab-order (segmented) (text-field "Name") (text-field "Phone number") (button "Toggle company"))
    (expect-dump (window :width 560 :height 259
                   (vstack :views 1
                     (vstack :views 4
                       (hstack :views 2
                         (image square.grid.2x2.fill)
                         (vstack :views 2
                           (text "Gallery" :text-style title2 :weight semibold)
                           (text "Controls, typography, colors, and shortcuts" :color secondary-label :text-style caption1)))
                       (vstack :views 2
                         (hstack :views 3
                           (spacer)
                           (segmented :items ("Controls" "Text" "Styles" "Shortcuts" "Locators" "Panes" "Focus" "Media" "Forms" "Scroll") :selected "Forms")
                           (spacer))
                         (vstack :views 4
                           (form-grid :columns (trailing fill) :rows 3 :height 58
                             (form-row
                               (text "Name")
                               (text-field ""))
                             (form-row
                               (text "Phone number")
                               (text-field "12"))
                             (form-row))
                           (button "Toggle company")
                           (form-grid :columns (leading center trailing) :rows 1 :height 16
                             (form-row
                               (text "Home")
                               (text "Work")
                               (text "Other")))
                           (form-grid :columns (trailing leading) :rows 0 :height 0)))
                       (shortcut)
                       (shortcut)))))
    (press "ArrowRight")
    (click (button "Toggle company"))
    (expect-focused (text-field "Phone number"))
    (click (button "Toggle company"))
    (expect-focused (text-field "Phone number"))
    (press "3")
    (expect-text (text-field "Phone number") "123")
    (expect-accessibility (window "Roc" :enabled #f
                            (scroll-area :enabled #f
                              (image "square.grid.2x2.fill")
                              (static-text :value "Gallery")
                              (static-text :value "Controls, typography, colors, and shortcuts")
                              (radio-group
                                (radio-button "Controls" :value 0)
                                (radio-button "Text" :value 0)
                                (radio-button "Styles" :value 0)
                                (radio-button "Shortcuts" :value 0)
                                (radio-button "Locators" :value 0)
                                (radio-button "Panes" :value 0)
                                (radio-button "Focus" :value 0)
                                (radio-button "Media" :value 0)
                                (radio-button "Forms" :value 1)
                                (radio-button "Scroll" :value 0))
                              (static-text :value "Name")
                              (text-field :value "")
                              (static-text :value "Phone number")
                              (text-field :value "123" :focused #t)
                              (button "Toggle company")
                              (static-text :value "Home")
                              (static-text :value "Work")
                              (static-text :value "Other"))))))
