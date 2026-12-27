; Folders side by side, each with one file. A job opens and lists every one, and holds
; one of them at a time. To open a file by its path costs the same beside any number: its
; folder and the file.
(test "folder-tree"
  (setup
    (local-storage "bench-scenario" "folder")
    (sizes "bench-size" 64 256 1024))
  (steps
    (click (button "Choose"))
    (folder "tests/fixtures/tree" :times size)
    (expect-visible (text "Chosen"))
    (click (button "Open one"))
    (await-work)
    (expect-visible (text "Some found"))
    (expect-growth constant)
    (expect-work (entry-scan = 0) (file-open = 2) (view-create = 0))
    (click (button "List every folder"))
    (await-work)
    (expect-visible (text "All found"))
    (expect-growth linear)
    (expect-handles :folder 1 :listing 0)
    (expect-workers :lost 0 :peak-mib-at-most 12)))
