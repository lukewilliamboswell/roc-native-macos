(test "a divider opens where it was left"
  (steps
    (choose (segmented) "Panes")
    (expect-split (split 1) :primary 220)
    (drag-divider (split 1) 180)
    (reload)
    (choose (segmented) "Panes")
    (expect-split (split 1) :primary 180)
    ; The arrow keys move the divider too, and it stays there.
    (focus (split 1))
    (press "ArrowRight")
    (press "ArrowRight")
    (expect-split (split 1) :primary 200)
    (reload)
    (choose (segmented) "Panes")
    (expect-split (split 1) :primary 200)
    ; A split that does not ask for it opens at its own size.
    (expect-split (split 2) :primary 90)))
