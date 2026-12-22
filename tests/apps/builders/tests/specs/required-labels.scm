(test "required control labels follow signals"
  (setup (local-storage "gallery-page" "required-labels"))
  (steps
    (expect-accessible (text-field "Display name") :role text-field :label "Display name" :value "Ada")
    (expect-absent (text-field "For example, Ada"))
    (expect-accessible (secure-field "Password") :role text-field :label "Password")
    (expect-accessible (list "Sample people") :role table :label "Sample people")
    (expect-accessible (within (list "Sample people") (text-field "Edit First sample")) :role text-field :label "Edit First sample")
    (fill (text-field "Edit Second sample") "Updated sample")
    (expect-absent (text-field "Edit Second sample"))
    (expect-accessible (text-field "Edit Updated sample") :role text-field :label "Edit Updated sample" :value "Updated sample")
    (expect-accessibility (window "builders" :enabled #f
                            (scroll-area :enabled #f
                              (group "Account" :enabled #f
                                (text-field "Display name" :value "Ada")
                                (static-text :value "Account"))
                              (text-field "Password")
                              (button "Clear name")
                              (button "Blank name")
                              (button "Restore name")
                              (button "Direction marks")
                              (button "Zero-width space")
                              (scroll-area :enabled #f
                                (table "Sample people" :rows 2
                                  (unknown :enabled #f
                                    (text-field "Edit First sample" :value "First sample"))
                                  (unknown :enabled #f
                                    (text-field "Edit Updated sample" :value "Updated sample" :focused #t)))))))
    (click (button "Clear name"))
    (expect-work (layout-pass = 0))
    (expect-absent (text-field "Display name"))
    (expect-accessible (within (group-box "Account") (text-field)) :role text-field :label "" :value "Ada")
    (expect-accessible (secure-field) :role text-field :label "")
    (click (button "Restore name"))
    (expect-accessible (text-field "  Display name  ") :role text-field :label "  Display name  ")
    (expect-accessible (secure-field "  Password  ") :role text-field :label "  Password  ")
    (click (button "Blank name"))
    (expect-accessible (within (group-box "Account") (text-field)) :role text-field :label "" :value "Ada")
    (expect-accessible (secure-field) :role text-field :label "")
    (click (button "Restore name"))
    (click (button "Direction marks"))
    ;; The labels contain U+200E and U+200F, respectively.
    (expect-absent (text-field "‎"))
    (expect-absent (secure-field "‏"))
    (expect-accessible (within (group-box "Account") (text-field)) :role text-field :label "")
    (expect-accessible (secure-field) :role text-field :label "")
    (click (button "Zero-width space"))
    ;; U+200B survives Roc's trim and is used verbatim on both paths.
    (expect-accessible (text-field "​") :role text-field :label "​")
    (expect-accessible (secure-field "​") :role text-field :label "​")))
