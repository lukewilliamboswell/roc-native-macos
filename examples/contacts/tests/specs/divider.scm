; The person moves the divider. A wider window then widens the card.
(test "divider"
  (steps
    (await-work)
    (drag-divider (split 1) 480)
    (expect-split (split 1) :primary 480)
    (window-size 1300 700)
    (expect-split (split 1) :primary 480)
    (expect-visible (button "Edit"))))
