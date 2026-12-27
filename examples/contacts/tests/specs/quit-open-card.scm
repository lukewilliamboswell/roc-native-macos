; A quit asks nothing about cards that nobody changed, also after a change was
; typed back.
(test "quit-open-card"
  (setup (worker-pool 1) (database "book" "tests/fixtures/two.db"))
  (steps
    (await-work)
    (activate (list-row "Ada Bell"))
    (await-work)
    (fill (within (window "Ada Bell") (combo-box "City")) "Oslo")
    (fill (within (window "Ada Bell") (combo-box "City")) "")
    (click (toolbar-item "New Contact"))
    (quit)
    (expect-exit)))
