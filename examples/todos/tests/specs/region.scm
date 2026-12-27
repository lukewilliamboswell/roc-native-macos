; The app is English, and the region of the user is Germany. The user then chooses
; another region in System Settings, and the app reads it at midnight at the latest.
(test "region"
  (setup (initial-time 1835352000000) (initial-region "en-DE"))
  (steps
    (await-work)
    (fill (text-field "New to-do") "Pack tea")
    (submit (text-field "New to-do"))
    (click (button "Details for Pack tea"))
    (toggle (checkbox "Remind me"))
    (set-time (time-picker "Remind at") (time 14 30))
    (expect-visible (text "Due 29. Feb 2028, 14:30"))
    (dismiss (popover "Details"))
    (set-region "en-US")
    (advance-time 43200000)
    (await-work)
    (expect-visible (text "Due Feb 29, 2028, 2:30 PM"))))
