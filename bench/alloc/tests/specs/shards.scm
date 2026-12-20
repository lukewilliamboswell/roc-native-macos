(test "eight allocation shards"
  (setup (worker-pool 8) (local-storage "alloc-iterations" "4000"))
  (steps
    (await-work)
    (expect-workers :started 8 :answered 8)
    (expect-visible (text "Completed 8 shards (checksum 64081171)"))))
