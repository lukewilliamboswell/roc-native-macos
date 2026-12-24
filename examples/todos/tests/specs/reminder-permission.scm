; To-Do asks for the permission when the person sets a reminder, and says at the
; reminder what is missing.
(test "reminder-permission"
  (setup (initial-time 1835352000000))
  (steps
    (await-work)
    (fill (text-field "New to-do") "Pack tea")
    (submit (text-field "New to-do"))
    (click (button "Details for Pack tea"))
    (expect-absent (text "Notifications are not allowed yet."))
    (toggle (checkbox "Remind me"))
    (await-work)
    (expect-visible (text "Notifications are not allowed yet."))
    (expect-visible (text "To-Do can remind you once you allow notifications."))
    ; Closing the dialog decides nothing, so macOS can ask again.
    (answer-notifications later)
    (await-work)
    (click (within (popover "Details") (button "Allow Notifications…")))
    (answer-notifications denied)
    (await-work)
    (expect-visible (text "Notifications are off for To-Do. Turn them on in System Settings."))
    (expect-absent (button "Allow Notifications…"))
    (expect-no-notification "task-1")
    (dismiss (popover "Details"))
    (expect-visible (text "Notifications are off for To-Do, so no reminder will come. Turn them on in System Settings."))
    ; The person does, and comes back to the app.
    (notifications allowed)
    (activate-window (window "todos"))
    (await-work)
    (expect-absent (text "Notifications are off for To-Do, so no reminder will come. Turn them on in System Settings."))
    (expect-waiting-notification "task-1" "Pack tea" "" (date 2028 2 29) (time 9 0))
    ; Without a reminder to come, the window says nothing of a No.
    (notifications denied)
    (toggle (checkbox "Pack tea"))
    (await-work)
    (expect-no-notification "task-1")
    (expect-absent (text "Notifications are off for To-Do, so no reminder will come. Turn them on in System Settings."))))
