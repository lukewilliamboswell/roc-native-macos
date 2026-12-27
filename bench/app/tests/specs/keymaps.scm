; Shortcuts of one chord, which all get another keymap in one turn. Each keeps its
; place among the others, and finding it must not go over them again for each.
(test "keymaps"
  (setup
    (local-storage "bench-scenario" "keymaps")
    (sizes "bench-size" 32 128 512))
  (steps
    (expect-growth linear)
    (press "ctrl+b" :heard true)
    (expect-growth constant)
    (expect-work (shortcut-visit = 1))
    (expect-visible (text "Chose 0"))
    (click (button "Change all"))
    (expect-growth linear)
    (expect-visible (text "Item 0 is 1"))
    ; The new keymap leaves the key to the page.
    (press "ctrl+b" :heard false)
    (expect-growth constant)
    (expect-work (shortcut-visit = 1))))
