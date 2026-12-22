; A combo box with many suggestions.
(test "combo"
  (setup
    (local-storage "bench-scenario" "combo")
    (sizes "bench-size" 100 1000 10000))
  (steps
    (expect-growth linear)
    (choose (combo-box "Options") "Item 7")
    (expect-growth constant)
    (expect-text (combo-box "Options") "Item 7")
    (fill (combo-box "Options") "Other")
    (expect-growth constant)
    (expect-text (combo-box "Options") "Other")
    (click (button "Change all"))
    (expect-growth linear)
    (choose (combo-box "Options") "Item 7 is 1")
    (expect-text (combo-box "Options") "Item 7 is 1")))
