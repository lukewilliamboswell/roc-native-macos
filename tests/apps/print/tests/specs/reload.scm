; Only the person can close the panel. A reload waits for it, so that no page meets a panel that it doesn't know.
(test "a reload waits for the panel"
  (steps
    (click (button "Show Card"))
    (click (button "Print Wide"))
    (await-work)
    (reload)
    (expect-visible (button "Print Wide"))
    (print-to-pdf)
    (await-work)
    (expect-visible (text "Nothing asked"))
    (expect-absent (button "Print Wide"))))
