; Stop also ends a print whose document is ready and is being measured. The list is
; long, so that takes far longer than the click. Its panel never comes, and the next
; print has its own.
(test "print-stop"
  (setup (worker-pool 1))
  (steps
    (await-work)
    (drop "tests/fixtures/directory.vcf")
    (await-work)
    (hold-answers)
    (menu "File" "Print…")
    (await-work 1)
    (expect-visible (text "Preparing the pages…"))
    (click (button "Stop"))
    (expect-absent (text "Preparing the pages…"))
    (await-work)
    (fill (toolbar-search) "Alma Ruiz")
    (await-work)
    (activate (list-row "Alma Ruiz"))
    (await-work)
    (activate-window (window "Alma Ruiz"))
    (press "cmd+p" :heard true)
    (await-work)
    (print-to-pdf)
    (await-work)
    (expect-printed "Alma Ruiz" :pages 1)))
