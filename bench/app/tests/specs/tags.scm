; One edit to a field of many tags changes one tag.
(test "tags"
  (setup
    (local-storage "bench-scenario" "tags")
    (sizes "bench-size" 16 64 256))
  (limits
    (growth 2 :command-bytes 1.1 :payload-bytes 1.1 :allocations 1.1 :allocated-bytes 1.1 :fix "plans/foundation/11-send-only-changed-tags.md")
    (growth 3 :command-bytes 1.1 :payload-bytes 1.1 :allocations 1.1 :allocated-bytes 1.1 :fix "plans/foundation/11-send-only-changed-tags.md"))
  (steps
    (expect-growth linear)
    (add-token (token-field "Tags") "extra")
    (expect-growth constant)
    (expect-visible (text "The last is extra"))
    (remove-token (token-field "Tags") "extra")
    (expect-growth constant)
    (expect-absent (text "The last is extra"))))
