; In an app with several windows an item belongs to none of them.
(test "status items of an app with windows"
  (setup (local-storage "menu-page" "status-item-windows"))
  (steps
    (menu-button (status-item "Tools") "Choose")
    (expect-visible (within (window "Read Notes") (text "Tools chosen")))
    (click (status-item "The ring"))
    (expect-visible (within (window "Read Notes") (text "Rang the ring")))))
