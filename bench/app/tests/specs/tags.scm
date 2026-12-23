; One edit to a field of many tags sends the field's tags once each way.
(test "tags"
  (setup
    (local-storage "bench-scenario" "tags")
    (sizes "bench-size" 16 64 256))
  (steps
    (expect-growth linear)
    (add-token (token-field "Tags") "extra")
    (expect-growth linear)
    (expect-work (text-layout <= 40))
    (expect-visible (text "The last is extra"))
    (remove-token (token-field "Tags") "extra")
    (expect-growth linear)
    (expect-work (text-layout <= 40))
    (expect-absent (text "The last is extra"))))
