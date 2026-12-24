; This app has no leave guard and shows no failure of a save that a quit waits for. The
; host tells the person, who can stay. The next quit has nothing left to tell.
(test "save-fails-at-quit"
  (setup
    (hold-answers))
  (steps
    (choose "Posts")
    (fail-store "saved-3" disk-full)
    (click (button "Save 40"))
    (quit)
    (await-work)
    (click (within (alert "Your changes could not be saved.") (button "Don’t Quit")))
    (expect-absent (alert "Your changes could not be saved."))
    (expect-visible (button "Save 40"))
    (quit)
    (expect-exit)))
