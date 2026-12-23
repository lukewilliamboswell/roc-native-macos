; The person clicks elsewhere without pressing Return first.
(test "a click keeps the title that is being edited"
  (setup
    (initial-time 1835352000000)
    (local-storage "todos" "todos/3\n42:-Pack tea\t\t\t\n43:-Buy biscuits\t\t\t"))
  (steps
    (focus (editable-text "Pack tea"))
    (fill (editable-text "Pack tea") "Pack green tea")
    (mark-metrics)
    (click (checkbox "Buy biscuits"))
    (expect-metric-delta turns 2)
    (expect-work (input-ignored = 0))
    (expect-visible (editable-text "Pack green tea"))
    (expect-checked (checkbox "Buy biscuits") true)
    (focus (editable-text "Pack green tea"))
    (fill (editable-text "Pack green tea") "Forget the tea")
    (press "Escape")
    (click (checkbox "Buy biscuits"))
    (expect-visible (editable-text "Pack green tea"))
    (expect-checked (checkbox "Buy biscuits") false)))
