; A stored palette can have a line that this version can't read, or more colours
; than fit. A change keeps them: when there is room, the last colour shows.
(test "stored"
  (setup (local-storage "palette" "lab(52 40 20) Rust\n000000 A\n000001 B\n000002 C\n000003 D\n000004 E\n000005 F\n000006 G\n000007 H\n000008 I\n000009 J\n00000A K\n00000B L\n00000C M\n00000D N\n00000E O\n00000F P\n000010 Q\n000011 R\n000012 S\n000013 T\n000014 U\n000015 V\n000016 W\n000017 X\n000018 Y"))
  (steps
    (expect-visible (text "24 of 24"))
    (expect-disabled (button "Add Colour") true)
    (select (within (list "Palette") (list-row 1)))
    (edit (within (list "Palette") (editable-text "A")) "Ink")
    (reload)
    (expect-visible (text "24 of 24"))
    (select (within (list "Palette") (list-row 1)))
    (press "Backspace" :heard true)
    (expect-visible (text "23 of 24"))
    (reload)
    (expect-visible (text "24 of 24"))
    (scroll (list "Palette") 23)
    (expect-visible (within (list "Palette") (editable-text "Y")))))
