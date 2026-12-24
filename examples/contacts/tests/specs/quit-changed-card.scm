; A card that is open and unchanged is no reason to ask. One with text that
; nobody saved is: Cancel keeps the text, and Save closes the card and lets the quit go on.
; Text in the sheet of a new contact keeps the app open.
(test "quit-changed-card"
  (setup (worker-pool 1) (database "book" "tests/fixtures/two.db"))
  (steps
    (await-work)
    (activate (list-row "Ada Bell"))
    (await-work)
    (fill (within (window "Ada Bell") (text-field "Company")) "Analytical Engines")
    (quit)
    (expect-visible (alert "Save the changes to “Ada Bell”?"))
    (click (within (alert "Save the changes to “Ada Bell”?") (button "Cancel")))
    (expect-absent (alert "Save the changes to “Ada Bell”?"))
    (expect-text (within (window "Ada Bell") (text-field "Company")) "Analytical Engines")
    (close-window (window "Ada Bell"))
    (expect-visible (alert "Save the changes to “Ada Bell”?"))
    (click (within (alert "Save the changes to “Ada Bell”?") (button "Cancel")))
    (click (toolbar-item "New Contact"))
    (fill (within (sheet "New Contact") (combo-box "City")) "Oslo")
    (quit)
    (expect-text (within (sheet "New Contact") (combo-box "City")) "Oslo")
    (click (within (sheet "New Contact") (button "Cancel")))
    (quit)
    (expect-visible (alert "Save the changes to “Ada Bell”?"))
    (hold-answers)
    (click (within (alert "Save the changes to “Ada Bell”?") (button "Save")))
    (await-work)
    (expect-exit)))
