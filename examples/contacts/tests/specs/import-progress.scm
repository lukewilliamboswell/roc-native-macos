; The bar follows the import, and a report draws nothing but the bar.
(test "import-progress"
  (setup (worker-pool 1))
  (steps
    (await-work)
    (hold-answers)
    (drop "tests/fixtures/directory.vcf")
    (expect-text (progress "Import") "busy")
    (mark-metrics)
    ; The job ends first, so the report that is due is its last.
    (advance-time 100)
    (expect-text (progress "Import") "2740590/2740590")
    (expect-work (progress-given = 1) (roc-turn = 1) (view-create = 0) (row-materialize = 0) (attr-apply = 1))
    (await-work)
    (expect-absent (progress "Import"))
    (expect-visible (text "Imported 10,000 contacts."))))
