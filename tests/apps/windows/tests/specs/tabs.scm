; Three windows of one `Engine.each` become tabs. The fourth stays by itself.
(test "Windows of one kind share a window as tabs"
  (setup (local-storage "window-start" "tabs"))
  (steps
    (activate-window (window "Ada"))
    (merge-windows)
    (expect-tree (window "Ada") (window :width _ :height _ :title "Ada" :tabs 3 _))
    (expect-tree (window "Cleo") (window :width _ :height _ :title "Cleo" :tabs 3 :behind #t _))
    (expect-tree (window "First") (window :width _ :height _ :title "First" _))
    ; A tab behind goes on hearing the app.
    (click (within (window "Ada") (button "Count in all")))
    (expect-text (within (window "Cleo") (text "Count: 1")) "Count: 1")
    ; The keys follow the tab that shows.
    (focus (within (window "Ada") (text-field "Note")))
    (press "x")
    (expect-visible (within (window "Ada") (text "Typed: x in Ada")))
    (activate-window (window "Ben"))
    (focus (within (window "Ben") (text-field "Note")))
    (expect-visible (within (window "Ben") (text "Active: Ben")))
    (press "y")
    (expect-text (within (window "Ada") (text "Typed: y in Ben")) "Typed: y in Ben")
    ; What a tab behind asks waits until it shows.
    (click (within (window "Ben") (button "Ask in Cleo")))
    (click (within (window "Ben") (button "Count in all")))
    (activate-window (window "Cleo"))
    (click (within (alert "Keep Cleo?") (button "Keep")))
    (expect-visible (within (window "Cleo") (text "Answer: Kept")))
    (click (within (window "Cleo") (button "Add lines to all")))
    (move-tab-to-window (window "Ada"))
    (expect-tree (window "Ada") (window :width _ :height _ :title "Ada" _))
    (expect-visible (within (window "Ada") (text "Active: Ada")))
    (expect-tree (window "Cleo") (window :width _ :height _ :title "Cleo" :tabs 2 _))))
