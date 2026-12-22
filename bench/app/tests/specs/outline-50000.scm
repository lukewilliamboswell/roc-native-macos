; An outline makes every open item, though only those in sight have native views.
(test "outline-50000"
  (setup
    (local-storage "bench-scenario" "outline")
    (local-storage "bench-size" "50000"))
  (limits
    (mount 1 :mount-or-window 44 :fix "plans/collections/15-make-outline-items-in-sight.md"))
  (steps
    (expect-work (row-materialize >= 1) (row-materialize <= 24) (view-create <= 90))
    (expect-visible (text "Item 0"))
    (select (outline-row "Item 3"))
    (expect-selected (outline-row "Item 3") true)))
