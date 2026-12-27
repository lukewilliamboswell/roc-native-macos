(test "element menus"
  (setup (local-storage "menu-page" "element-menus"))
  (steps
    (expect-accessibility (window "menus" :enabled #f
                            (scroll-area :enabled #f
                              (group "Outer target, Inner target" :enabled #f
                                (static-text :value "Outer target")
                                (static-text :value "Inner target"))
                              (text-field "Document title" :value "Try the Edit menu" :focused #t)
                              (menu-button "Options")
                              (menu-button "Empty")
                              (menu-button "Unavailable" :enabled #f)
                              (button "Remove First Soon")
                              (scroll-area :enabled #f
                                (table "Menu rows" :rows 2
                                  (unknown :enabled #f
                                    (static-text :value "First"))
                                  (unknown :enabled #f
                                    (static-text :value "Second"))))
                              (static-text :value "No command"))))
    (context-menu (text "Outer target") "Choose")
    (expect-visible (text "Outer chosen"))
    (context-menu (text "Inner target") "More" "Choose")
    (expect-visible (text "Inner chosen"))
    (expect-tree (menu-button "Empty") (menu-button "Empty" :items ()))
    (expect-tree (menu-button "Unavailable")
      (menu-button "Unavailable" :items ("Choose") :enabled #f))
    (focus (menu-button "Options"))
    (press "cmd+9" :heard false)
    (expect-focused (menu-button "Options"))
    (expect-visible (text "Inner chosen"))
    (menu-button (menu-button "Options") "More" "Apply")
    (expect-visible (text "Applied"))
    (context-menu (text-field "Document title") "Choose")
    (expect-visible (text "Field chosen"))
    ; The wrapped field can still take focus and replace a native text selection.
    (focus (text-field "Document title"))
    (expect-focused (text-field "Document title"))
    (select-text (text-field "Document title") 0 17)
    (type (text-field "Document title") "Edited")
    (expect-text (text-field "Document title") "Edited")
    (expect-focused (text-field "Document title"))
    (expect-visible (text "Field chosen"))
    ; The second row moves to the first slot after the action removes its predecessor.
    (context-menu (within (list "Menu rows") (list-row "First")) "Remove")
    (expect-visible (text "Removed First"))
    (expect-absent (list-row "First"))
    (context-menu (within (list "Menu rows") (list-row 1)) "Choose")
    (expect-visible (text "Chose Second"))))
