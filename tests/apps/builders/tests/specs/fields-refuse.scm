; The app keeps no text that is typed here. The engine sends the old text back
; for each edit, also for the second one, although the app's text never changed.
(test "a refused edit leaves an ordinary field as it was"
  (setup (local-storage "gallery-page" "required-labels"))
  (steps
    (select-text (text-field "Display name") 1 1)
    (type (text-field "Display name") "x")
    (expect-text (text-field "Display name") "Ada")
    (type (text-field "Display name") "y")
    (expect-text (text-field "Display name") "Ada")
    (expect-focused (text-field "Display name"))))
