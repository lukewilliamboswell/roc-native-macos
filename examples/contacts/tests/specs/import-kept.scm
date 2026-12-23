; The last run of this import kept its people, and its answer got lost. The page
; asks again with the same first id. The job then answers what it kept and reads no
; file, so nobody is there twice, also when the file has other people by now.
(test "import-kept"
  (setup (worker-pool 1) (database "book" "tests/fixtures/kept-import.db"))
  (steps
    (await-work)
    (expect-visible (text "3 of 3"))
    (drop "tests/fixtures/directory.vcf")
    (await-work)
    (expect-visible (text "Imported 1 contact."))
    (expect-visible (text "3 of 3"))))
