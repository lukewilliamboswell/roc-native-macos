; A menu is built when it opens. It costs its own items, and not the rows of its list.
(test "local menus"
  (setup
    (local-storage "bench-scenario" "local-menus")
    (sizes "bench-size" 1024 4096 16384))
  (limits
    (growth 6 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (expect-growth linear)
    (expect-work (menu-item-insert = 0))
    (select (list-row "Item 5"))
    (context-menu (list-row "Item 3") "Pick")
    ; The engine makes the items here, once. The room that its lists of nodes then take
    ; says nothing about a menu, so the next one is judged.
    (expect-visible (text "Chose 3"))
    (context-menu (list-row "Item 4") "Pick")
    (expect-growth constant)
    (expect-visible (text "Chose 4"))
    (click (button "Change all"))
    (expect-growth linear)
    ; A menu for many rows asks for the keys of all of them.
    (select (list-row "Item 5 is 1"))
    (select-all)
    (context-menu (list-row "Item 5 is 1") "Pick")
    (expect-growth linear)
    (expect-visible (text "Chose 0"))
    (menu-button (menu-button "Choose") "Item 2 is 1")
    (expect-growth linear)
    (expect-visible (text "Chose 2"))
    (click (button "Change one"))
    (expect-growth constant)))
