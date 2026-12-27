; A list and a text area reach the edges of the panel that frames them, in light and dark.
(test "panels"
  (steps
    (press "cmd+6" :heard true)
    (scroll-to (list "Parts"))
    (select (within (list "Parts") (list-row "Cover")))
    (expect-selected (within (list "Parts") (list-row "Cover")) true)
    (focus (list "Parts"))
    (press "ArrowDown")
    (expect-selected (within (list "Parts") (list-row "Contents")) true)
    (fill (text-area "Remarks") "The map needs both pages.")
    (expect-text (text-area "Remarks") "The map needs both pages.")
    (toolbar-menu (toolbar-item "Appearance") "Light")
    (screenshot "panels-light")
    (toolbar-menu (toolbar-item "Appearance") "Dark")
    (screenshot "panels-dark")))
