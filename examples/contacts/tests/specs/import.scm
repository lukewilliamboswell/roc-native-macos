; The worker parses 10,000 cards. AppKit only mounts the visible rows.
; The page allocation bound includes decoding names and saving the row IDs.
(test "import"
  (setup (worker-pool 1))
  (limits
    (effect-answer 1 :engine-and-roc 40 :fix "plans/network/05-sqlite-between-jobs.md"))
  (steps
    (mark-metrics)
    (drop "tests/fixtures/directory.vcf")
    (await-work)
    (expect-allocated-bytes-at-most :dev 65511325)
    (expect-workers :answered 1 :lost 0)
    (expect-work (roc-turn <= 12) (view-create <= 140) (row-materialize <= 45))
    (expect-visible (text "Imported 10000 contacts."))
    (expect-visible (text "10200 of 10200"))
    (fill (search-field "Search contacts") "Directory Contact 10000")
    (expect-visible (text "1 of 10200"))
    (select (list-row "Directory Contact 10000"))
    (expect-visible (text "directory.10000@example.com" 2))))
