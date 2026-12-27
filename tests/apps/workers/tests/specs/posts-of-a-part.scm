; The part of the page that posted goes away while its posts wait. The one
; that stops with it is never sent, and the one that is kept is answered.
(test "posts-of-a-part"
  (setup
    (hold-answers))
  (steps
    (choose "Posts")
    (click (button "Post 32"))
    (click (button "Show or hide the part"))
    (click (button "Post from the part"))
    (expect-waiting-effects 2)
    (click (button "Show or hide the part"))
    (expect-waiting-effects 1)
    (await-work)
    (expect-waiting-effects 0)
    (expect-visible (text "Answered: 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 kept"))))
