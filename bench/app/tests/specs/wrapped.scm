; A wrapping label shows the whole of one long text, so its height follows it.
(test "wrapped"
  (setup
    (local-storage "bench-scenario" "wrapped")
    (sizes "bench-size" 2000 16000 128000))
  (steps
    (expect-growth linear)
    (click (button "Change one"))
    (expect-visible (text "Item 0 is 1"))
    (expect-growth constant)
    (click (button "Switch appearance"))
    (expect-growth constant)
    (expect-work (text-layout = 0))
    (click (button "Change all"))
    (expect-growth linear)
    ; The height of a line is known for each font, so only the label itself
    ; asks to be measured again.
    (expect-work (text-layout >= 2000) (size-request <= 12))))
