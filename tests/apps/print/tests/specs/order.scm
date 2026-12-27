; Two prints asked for at once open one panel after the other.
(test "panels wait for each other"
  (steps
    (click (button "Two at Once"))
    (await-work)
    (print-to-pdf)
    (await-work)
    (expect-visible (text "Printed First"))
    (expect-printed "First" :pages 1)
    (print-to-pdf)
    (await-work)
    (expect-visible (text "Printed Second"))
    (expect-printed "Second" :pages 2)))
