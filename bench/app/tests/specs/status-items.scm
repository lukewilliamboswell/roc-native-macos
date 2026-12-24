; A tick costs its title and a toggled entry costs itself, however long the menu is
; and whether it is open. Opening it costs its entries, once.
(test "status items"
  (setup
    (local-storage "bench-scenario" "status-items")
    (sizes "bench-size" 8 64 512))
  (limits
    (growth 3 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record")
    (growth 6 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (expect-growth linear)
    (expect-work (menu-item-insert = 0))
    (click (button "Tick"))
    (expect-growth constant)
    (expect-work (menu-item-insert = 0))
    (expect-text (status-item "Bench item") "1")
    (click (button "Change one"))
    (expect-growth constant)
    (expect-work (menu-item-insert = 0))
    (menu-button (status-item "Bench item") "Item 3")
    (expect-growth linear)
    (expect-visible (text "Chose 3"))
    ; The items stay until another menu opens, so this is what an open menu costs.
    (click (button "Tick"))
    (expect-growth constant)
    (expect-work (menu-item-insert = 0))
    (click (button "Change one"))
    (expect-growth constant)
    (expect-work (menu-item-insert = 0))))
