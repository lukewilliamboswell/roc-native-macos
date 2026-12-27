; What the person typed stays in a window that hides, and so does their place in it.
(test "hide while typing"
  (setup (local-storage "window-start" "hiding"))
  (steps
    (focus (text-field "Note"))
    (fill (text-field "Note") "Half a")
    (menu-button (status-item "Clock") "Hide")
    (expect-window hidden)
    (menu-button (status-item "Clock") "Show")
    (expect-focused (text-field "Note"))
    (type (text-field "Note") " sentence")
    (expect-text (text-field "Note") "Half a sentence")))
