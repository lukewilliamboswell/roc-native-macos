; A reload drops the posts that wait with the page that made them.
(test "posts-reloaded"
  (setup
    (hold-answers))
  (expect-jobs :cancelled 32)
  (steps
    (choose "Posts")
    (click (button "Post 40"))
    (expect-waiting-effects 8)
    (reload)
    (expect-pending-effects 0)
    (expect-waiting-effects 0)
    (choose "Posts")
    (expect-visible (text "No answers yet"))))
