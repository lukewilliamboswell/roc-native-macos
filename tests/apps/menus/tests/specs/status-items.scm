; Two items of one app: one has a menu, and the other is pressed.
(test "status items"
  (setup (local-storage "menu-page" "status-items"))
  (steps
    (expect-text (status-item "Tools") "")
    (expect-accessible (status-item "Tools") :label "Tools" :value "")
    (menu-button (status-item "Tools") "Choose")
    (expect-visible (text "Tools chosen"))
    (menu-button (status-item "Tools") "More" "Busy")
    (expect-text (status-item "Tools") "Busy")
    (click (status-item "The ring"))
    (expect-visible (text "Rang the ring"))
    ; The new item has the key of the one that it replaces.
    (click (button "Replace Ring"))
    (click (status-item "The second ring"))
    (expect-visible (text "Rang the second ring"))
    (expect-absent (status-item "The ring"))
    ; The menu closes when its item goes.
    (click (button "Take Tools Away Soon"))
    (menu-button (status-item "Tools"))
    (advance-time 1000)
    (expect-absent (status-item "Tools"))
    (click (button "Bring Tools Back"))
    ; The choice removes the item that it came from.
    (menu-button (status-item "Tools") "Take Away")
    (expect-visible (text "Taken away"))
    (expect-absent (status-item "Tools"))))
