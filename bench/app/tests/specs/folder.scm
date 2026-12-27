; A job lists a folder of 250, 1,000 and 4,000 files. It holds one piece at a time,
; so its memory stays the same, and a job that stops after the first piece reads no more
; than that.
(test "folder"
  (setup
    (local-storage "bench-scenario" "folder")
    (sizes "bench-size" 250 1000 4000))
  (steps
    (click (button "Choose"))
    (folder "tests/fixtures/pile" :times size)
    (expect-visible (text "Chosen"))
    (click (button "List the first piece"))
    (await-work)
    (expect-visible (text "Some found"))
    (expect-growth constant)
    (expect-work (entry-scan <= 256) (view-create = 0))
    (click (button "List"))
    (await-work)
    (expect-visible (text "All found"))
    (expect-growth linear)
    (expect-handles :folder 1 :listing 0)
    (expect-workers :lost 0 :peak-mib-at-most 12)))
