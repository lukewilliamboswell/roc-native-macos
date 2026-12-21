; The host-owned bar in the bare fixture. AppKit supplies Services entries,
; the Window menu's window list, Dictation and Emoji & Symbols in Edit,
; and the Help search field. App-declared commands will join the standard menus.
(test "standard menu bar"
  (steps
    (expect-menu-bar
      (menu-bar
        (menu "menus"
          (item "About menus")
          (separator)
          (menu "Services")
          (separator)
          (item "Hide menus" :key "cmd+h")
          (item "Hide Others" :key "cmd+opt+h")
          (item "Show All")
          (separator)
          (item "Quit menus" :key "cmd+q"))
        (menu "File"
          (item "Close Window" :key "cmd+w"))
        (menu "Edit"
          (item "Undo" :key "cmd+z")
          (item "Redo" :key "cmd+shift+z")
          (separator)
          (item "Cut" :key "cmd+x")
          (item "Copy" :key "cmd+c")
          (item "Paste" :key "cmd+v")
          (item "Delete")
          (item "Select All" :key "cmd+a"))
        (menu "View"
          (item "Reload" :key "cmd+r")
          (item "Show Toolbar" :key "opt+cmd+t")
          (item "Enter Full Screen" :key "cmd+ctrl+f"))
        (menu "Window"
          (item "Minimize" :key "cmd+m")
          (item "Zoom")
          (separator)
          (item "Bring All to Front"))
        (menu "Help")))))
