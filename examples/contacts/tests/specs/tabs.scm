; Open cards become tabs of one window, and the directory stays by itself.
(test "contact cards as tabs"
  (setup
    (database "book" "tests/fixtures/two.db"))
  (steps
    (await-work)
    (activate (within (window "Contacts") (list-row "Ada Bell")))
    (await-work)
    (activate (within (window "Contacts") (list-row "Zoe Young")))
    (await-work)
    (activate-window (window "Zoe Young"))
    (merge-windows)
    (expect-tree (window "Zoe Young") (window :width _ :height _ :title "Zoe Young" :tabs 2 _))
    (fill (within (window "Zoe Young") (text-field "Company")) "Zoe's Studio")
    (activate-window (window "Ada Bell"))
    (fill (within (window "Ada Bell") (text-field "Company")) "Bell")
    (activate-window (window "Zoe Young"))
    ; Its question brings the closing tab to the front.
    (close-window (window "Ada Bell"))
    (click (within (alert "Save the changes to “Ada Bell”?") (button "Don’t Save")))
    (expect-absent (window "Ada Bell"))
    (expect-text (within (window "Zoe Young") (text-field "Company")) "Zoe's Studio")
    (focus (within (window "Zoe Young") (text-field "Company")))
    (press "x")
    (expect-text (within (window "Zoe Young") (text-field "Company")) "x")))
