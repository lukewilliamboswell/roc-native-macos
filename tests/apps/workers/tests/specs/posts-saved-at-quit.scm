; A quit waits for saves that have no slot yet, also when only jobs that save
; nothing are running. The turns go on meanwhile, because each answer has to free
; a slot for the next one.
(test "posts-saved-at-quit"
  (setup
    (hold-answers))
  (steps
    (choose "Posts")
    (click (button "Post 32"))
    (click (button "Save 40"))
    (expect-pending-effects 32)
    (expect-waiting-effects 40)
    (quit)
    (expect-visible (button "Save 40"))
    (await-work)
    (expect-exit)))
