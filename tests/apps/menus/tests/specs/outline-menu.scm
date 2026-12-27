; A row of an outline keeps its triangle and its selection with a menu around it.
(test "outline menus"
  (setup (local-storage "menu-page" "outline-menus"))
  (steps
    (select (outline-row "Music"))
    (expect-visible (text "Selected Music"))
    (expect-tree (outline-row "Pictures") (tooltip "The folder Pictures" _))
    (hover (outline-row "Pictures"))
    (expect-visible (text "Over Pictures"))
    (context-menu (outline-row "Pictures") "Open")
    (expect-visible (text "Opened Pictures"))
    (expect-visible (text "Selected Music"))
    (context-menu (outline-row "Music") "Open")
    (expect-visible (text "Opened Music"))))
