; The records change while their number stays the same. A range made on the
; old rows is refused, because its positions name other records now.
(test "paged-changed"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000"))
  (steps
    (await-work)
    (select (list-row "Record 2"))
    ; The old rows stay on screen until the worker answers.
    (hold-worker-replies)
    (click (button "Change Records"))
    ; A gesture works out once which rows it reaches, not in every row.
    (mark-metrics)
    (select (list-row "Record 6") :shift)
    (expect-allocations-at-most :dev 513)
    (await-work)
    (expect-visible (text "The records changed. Select the range again."))
    (expect-visible (text "1 selected"))
    (expect-selected (list-row "Record 2") true)
    (expect-selected (list-row "Record 6") false)
    (expect-selected (list-row "Record 7") false)
    ; A new version ends the anchor too, but the list keeps its place.
    (scroll 500)
    (await-work)
    (select (list-row "Record 502"))
    (click (button "Change Records"))
    (await-work)
    (expect-visible (list-row "Record 502"))
    (select (list-row "Record 504") :shift)
    (expect-visible (text "1 selected"))
    (mark-metrics)
    (hold-worker-replies)
    (select (list-row "Record 507") :shift)
    (expect-allocations-at-most :dev 517)
    (await-work)
    (expect-visible (text "4 selected"))
    (expect-selected (list-row "Record 505") true)
    (expect-absent (text "The records changed. Select the range again."))))
