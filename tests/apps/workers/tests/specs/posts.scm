; More posts in one turn than the app may have requests in flight. The rest
; wait, and are sent in the order of the posts. One worker answers in that order too.
(test "posts"
  (setup
    (worker-pool 1) (hold-answers))
  (steps
    (choose "Posts")
    (click (button "Post 40"))
    (expect-pending-effects 32)
    (expect-waiting-effects 8)
    (expect-visible (text "No answers yet"))
    (await-work)
    (expect-pending-effects 0)
    (expect-waiting-effects 0)
    (expect-visible (text "Answered: 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40"))))
