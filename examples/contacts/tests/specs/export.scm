; Each worker prepares a file and hands it to a save command. Run with
; ROC_SAVE_DIR to inspect the two files written by the native host.
(test "export"
  (setup (worker-pool 1))
  (steps
    (fill (search-field "Search contacts") "Alma Ruiz")
    (expect-visible (text "1 of 200"))
    (mark-metrics)
    (click (button "Export vCard…"))
    (await-work)
    (expect-visible (text "Prepared contacts.vcf."))
    (expect-metric-delta service_commands 1)
    (mark-metrics)
    (click (button "Export CSV…"))
    (await-work)
    (expect-workers :answered 2 :lost 0)
    (expect-metric-delta service_commands 1)
    (expect-visible (text "Prepared contacts.csv."))))
