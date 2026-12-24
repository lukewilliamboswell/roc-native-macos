; A focus that the app sends while a window opens stays, and a later one wins.
(test "focus-opening"
  (setup (local-storage "window-start" "focus"))
  (steps
    (expect-focused (within (window "Opens") (button "First")))
    (expect-focused (within (window "Comes to the front") (button "Second")))))
