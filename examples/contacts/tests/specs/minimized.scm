; Opening a contact whose window is in the Dock brings that window back.
(test "minimized"
  (setup (database "book" "tests/fixtures/two.db"))
  (steps
    (await-work)
    (activate (within (window "Contacts") (list-row "Ada Bell")))
    (await-work)
    (activate-window (window "Ada Bell"))
    (set-window-state minimized)
    (expect-tree (window "Ada Bell") (window :width _ :height _ :state minimized :title "Ada Bell" _))
    (activate (within (window "Contacts") (list-row "Ada Bell")))
    (await-work)
    (expect-tree (window "Ada Bell") (window :width _ :height _ :title "Ada Bell" _))))
