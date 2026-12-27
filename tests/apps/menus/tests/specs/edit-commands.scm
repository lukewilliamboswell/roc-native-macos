(test "Delete, Undo and Redo of the Edit menu"
  (setup (local-storage "menu-page" "edit-commands"))
  (steps
    ; Nothing is selected and nothing can be taken back.
    (press "Backspace" :heard false)
    (press "cmd+z" :heard false)
    (focus (list "Trees"))
    (select (list-row 2))
    ; Undo is dimmed until the first of the two keys has had its turn.
    (at-once
      (press "Backspace")
      (press "cmd+z"))
    (expect-visible (text "Trees: Ash, Birch, Cedar"))
    (expect-menu-bar :contains
      (menu-bar
        (menu "Edit"
          (item "Undo" :key "cmd+z")
          (item "Redo Remove Birch" :key "cmd+shift+z")
          (separator)
          (item "Cut" :key "cmd+x")
          (item "Copy" :key "cmd+c")
          (item "Paste" :key "cmd+v")
          (item "Delete")
          (item "Select All" :key "cmd+a"))))
    (press "Backspace" :heard true)
    (expect-visible (text "Trees: Ash, Cedar"))
    (expect-menu-bar :contains
      (menu-bar
        (menu "Edit"
          (item "Undo Remove Birch" :key "cmd+z")
          (item "Redo" :key "cmd+shift+z")
          (separator)
          (item "Cut" :key "cmd+x")
          (item "Copy" :key "cmd+c")
          (item "Paste" :key "cmd+v")
          (item "Delete")
          (item "Select All" :key "cmd+a"))))
    (select (list-row 1))
    (press "Backspace" :heard true)
    (expect-visible (text "Trees: Cedar"))
    ; Two of them at once take back two changes, the last one first.
    (at-once
      (press "cmd+z")
      (press "cmd+z"))
    (expect-visible (text "Trees: Ash, Birch, Cedar"))
    (expect-selected (list-row 2) true)
    (press "cmd+z" :heard false)
    (press "cmd+shift+z" :heard true)
    (expect-visible (text "Trees: Ash, Cedar"))
    (press "cmd+z" :heard true)
    (expect-visible (text "Trees: Ash, Birch, Cedar"))
    (expect-selected (list-row 2) true)
    ; Only the rows take the Delete key.
    (focus (button "Use the Delete key"))
    (press "Backspace" :heard false)
    (focus (slider "Height"))
    (press "Backspace" :heard false)
    (expect-visible (text "Trees: Ash, Birch, Cedar"))
    (focus (list "Trees"))
    (press "Backspace" :heard true)
    (expect-visible (text "Trees: Ash, Cedar"))
    ; The text comes first while it has something to take back.
    (fill (text-field "Document title") "Oak")
    (press "Backspace")
    (expect-text (text-field "Document title") "Oa")
    (expect-menu-bar :contains
      (menu-bar
        (menu "Edit"
          (item "Undo Typing" :key "cmd+z")
          (item "Redo" :key "cmd+shift+z")
          (separator)
          (item "Cut" :key "cmd+x")
          (item "Copy" :key "cmd+c")
          (item "Paste" :key "cmd+v")
          (item "Delete")
          (item "Select All" :key "cmd+a"))))
    (expect-visible (text "Trees: Ash, Cedar"))
    (press "cmd+z" :heard true)
    (expect-text (text-field "Document title") "Try the Edit menu")
    (expect-visible (text "Trees: Ash, Cedar"))))
