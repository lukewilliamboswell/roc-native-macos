; Pictures from one asset.
(test "images"
  (setup
    (local-storage "bench-scenario" "images")
    (sizes "bench-size" 64 256 1024))
  (limits
    (growth 2 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record")
    (growth 2 :view-measure 1.1 :fix "plans/foundation/14-lay-out-only-what-changed.md"))
  (steps
    (expect-growth linear)
    (expect-visible (image "Item 63"))
    (click (button "Change one"))
    (expect-growth constant)
    (expect-visible (image "Item 0 is 1"))
    (click (button "Change all"))
    (expect-growth linear)
    (expect-visible (image "Item 0 is 2"))
    (expect-visible (image "Item 63 is 1"))))
