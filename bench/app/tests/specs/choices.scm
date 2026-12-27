; A pick costs the same with any number of choices, and a changed list costs the
; list once. The menu replaces only the items that differ.
(test "choices"
  (setup
    (local-storage "bench-scenario" "choices")
    (sizes "bench-size" 10 100 1000))
  (steps
    (expect-growth linear)
    (choose (dropdown "Options") "Item 7")
    (expect-growth constant)
    (expect-text (dropdown "Options") "Item 7")
    (click (button "Change one"))
    (expect-growth linear)
    (expect-text (dropdown "Options") "Item 7")
    (click (button "Change all"))
    (expect-growth linear)
    (expect-text (dropdown "Options") "Item 7 is 1")))
