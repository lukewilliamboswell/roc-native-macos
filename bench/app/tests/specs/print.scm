; A job describes a document of about 10, 100 and 1,000 pages, and the page prints it.
; Each word is measured once, before the panel, and the main thread does the same at
; every size.
(test "print"
  (setup
    (local-storage "bench-scenario" "print")
    (sizes "bench-size" 10 100 1000))
  (steps
    (click (button "Open"))
    (await-work)
    (expect-growth linear)
    (expect-work (print-word >= 5000) (print-page = 0) (roc-turn <= 3) (view-create = 0))
    (print-to-pdf)
    (await-work)
    (expect-visible (text "Printed"))
    (expect-growth linear)
    (expect-work (print-word = 0) (print-page >= 8) (roc-turn = 1) (view-create = 0))
    (expect-workers :lost 0 :peak-mib-at-most 12)))
