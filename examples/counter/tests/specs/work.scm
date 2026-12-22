; A click updates the text in one turn without creating views. This spec
; also bounds allocation and checks that an increment and decrement leave
; no additional allocations live.
; https://lukewilliamboswell.github.io/roc-native-macos/specs.html#work-metrics
(test "work"
  (steps
    (expect-work (view-create >= 1))
    (mark-metrics)
    (click (button "+"))
    (expect-metric-delta turns 1)
    (expect-metric-delta set_text 1)
    (await-work)
    (expect-work (roc-turn = 1) (view-create = 0))
    (expect-work (view-remove = 0))
    (expect-metric-delta create_element 0)
    (expect-metric-delta scopes_created 0)
    (expect-metric-delta-at-most derived_calls_into_roc 2)
    ; The first click also enables minus.
    (expect-disabled (button "−") false)
    (expect-allocations-at-most :dev 27)
    (expect-allocated-bytes-at-most :dev 6712)
    (mark-metrics)
    (click (button "+"))
    (expect-metric-delta turns 1)
    (expect-metric-delta set_text 1)
    ; The enabled signal is still checked while the same control stays enabled.
    ; Re-record with specialization when the speed profile can use it again.
    (expect-allocations-at-most :dev 25)
    (expect-allocated-bytes-at-most :dev 6424)
    (click (button "−"))
    (expect-no-new-live-allocations)
    (mark-metrics)
    (click (button "Reset"))
    (click (button "Reset"))
    (expect-metric-delta turns 2)
    (expect-metric-delta set_text 1)))
