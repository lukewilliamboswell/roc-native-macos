; A click updates the text in one turn without creating views. This spec
; also bounds allocation and checks that an increment and decrement leave
; no additional allocations live.
; https://lukewilliamboswell.github.io/roc-native-macos/specs.html#work-metrics
(test "work"
  (steps
    (expect-work (view-create >= 1))
    (mark-metrics)
    (click (button "Increase"))
    (expect-metric-delta turns 1)
    ; The count, and Decrease is enabled.
    (expect-metric-delta patches_emitted 2)
    (await-work)
    (expect-work (roc-turn = 1) (view-create = 0))
    (expect-work (view-remove = 0))
    (expect-metric-delta create_element 0)
    (expect-metric-delta scopes_created 0)
    (expect-metric-delta-at-most derived_calls_into_roc 2)
    ; The first click also enables Decrease.
    (expect-disabled (button "Decrease") false)
    (expect-allocations-at-most :dev 14)
    (expect-allocated-bytes-at-most :dev 4136)
    (mark-metrics)
    (click (button "Increase"))
    (expect-metric-delta turns 1)
    (expect-metric-delta patches_emitted 1)
    ; The enabled signal is still checked while the same control stays enabled.
    ; Re-record with specialization when the speed profile can use it again.
    (expect-allocations-at-most :dev 11)
    (expect-allocated-bytes-at-most :dev 3776)
    (click (button "Decrease"))
    (expect-no-new-live-allocations)
    (mark-metrics)
    (click (button "Reset"))
    (click (button "Reset"))
    (expect-metric-delta turns 2)
    (expect-metric-delta patches_emitted 2)))
