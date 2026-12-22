; A failed job keeps the last page and offers to try again.
(test "paged-failure"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000"))
  (steps
    (await-work)
    (scroll 500)
    (await-work)
    (expect-visible (list-row "Record 500"))
    (fill (search-field) "fail")
    (await-work)
    (expect-visible (text "The records could not be read."))
    (expect-visible (list-row "Record 500"))
    (expect-workers :answered 3)
    (click (button "Try Again"))
    (await-work)
    (expect-workers :answered 4)
    (expect-visible (list-row "Record 500"))
    ; Scrolling asks again too, and the next good answer clears the message.
    (clear (search-field))
    (await-work)
    (expect-absent (text "The records could not be read."))
    (scroll 700)
    (await-work)
    (expect-visible (list-row "Record 700"))))
