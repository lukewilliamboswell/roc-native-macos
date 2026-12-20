; Sixteen labels, twenty writes apiece, one layout pass after mount.
(test "budget"
  (setup
    (local-storage "rows-n" "0")
    (local-storage "rows-list" "budget"))
  (steps
    (click (button "Rewrite rows"))))
