; Find a control from the toolbar, the menu bar and the tree, in light and dark.
(test "categories"
  (steps
    (press "cmd+f" :heard true)
    (expect-focused (toolbar-search))
    (press "s") (press "l") (press "i") (press "d")
    (expect-visible (within (list "Categories") (text "Slider")))
    (expect-absent (within (list "Categories") (list-row "Buttons")))
    (press "Enter")
    (expect-selected (within (list "Categories") (list-row "Selection")) true)
    (expect-visible (text "Choose between options, or set a value in a range."))
    (fill (toolbar-search) "carousel")
    (expect-visible (text "No control matches “carousel”."))
    ; Return without a match stays here.
    (press "Enter")
    (expect-visible (text "Choose between options, or set a value in a range."))
    (clear (toolbar-search))
    ; The symbols have different widths.
    (expect-aligned (within (list "Categories") (text "Buttons")) (within (list "Categories") (text "Collections")) (within (list "Categories") (text "Feedback")))
    (select (within (list "Categories") (list-row "Collections")))
    (collapse (outline-row "Buttons"))
    (expect-absent (outline-row "Menu button"))
    (expand (outline-row "Buttons"))
    (activate (outline-row "Menu button"))
    (expect-visible (text "Start an action, or offer several in a menu."))
    (toolbar-menu (toolbar-item "Appearance") "Dark")
    (expect-visible (within (status-bar) (text "Dark")))
    (press "cmd+8" :heard true)
    (expect-visible (text-field "Mini name"))
    (screenshot "readme")
    ; The choice is there again at the next launch.
    (reload)
    (expect-visible (within (status-bar) (text "Dark")))))
