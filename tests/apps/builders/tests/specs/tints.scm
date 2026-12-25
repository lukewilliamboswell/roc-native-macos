; A tint is on every control that AppKit can tint, and changes nothing that
; VoiceOver reads. A usual tint isn't in the tree.
(test "controls in a colour of the app's own"
  (setup (env "MACOS_GALLERY_PAGE" "tints"))
  (steps
    (expect-tree (button "Standard button") (button "Standard button"))
    (expect-tree (button "Purple button") (button "Purple button" :tint purple))
    (expect-tree (button "Purple plain") (button "Purple plain" :tint purple))
    (expect-tree (menu-button "Purple menu") (menu-button "Purple menu" :items () :tint purple))
    (expect-tree (link "Standard link") (link "Standard link"))
    (expect-tree (link "Purple link") (link "Purple link" :tint purple))
    (expect-accessible (link "Purple link") :role link :label "Purple link")
    (expect-tree (segmented "Own span") (segmented :items ("Day" "Week") :selected "Week" :tint adaptive:1a3359:bfd9ff))
    (expect-tree (checkbox "Standard check") (checkbox "Standard check" :checked #t))
    (expect-tree (checkbox "Purple check") (checkbox "Purple check" :checked #t :tint purple))
    (expect-tree (checkbox "Off some") (checkbox "Off some" :checked mixed :tint purple :enabled #f))
    (expect-tree (button "Submit") (button "Submit" :tint teal))
    (expect-tree (segmented "Pages") (segmented :items ("One" "Two") :selected "One" :tint teal))
    (expect-accessible (button "Purple button") :role button :label "Purple button")
    (expect-disabled (button "Off button") true)
    (slide (slider "Purple slider") 60)
    (screenshot "tints")
    ; From its limit on, a level has the system's colour, and still its value.
    (slide (slider "Purple slider") 95)
    (expect-text (slider "Own slider") "95")
    (expect-accessible (level "Purple level") :role level-indicator :label "Purple level" :value "95")))
