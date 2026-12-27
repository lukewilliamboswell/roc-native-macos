; Every storage class goes to SQLite and comes back.
(test "cells"
  (setup (worker-pool 1))
  (steps
    (click (button "Cells"))
    (await-work)
    (expect-visible (text "Every cell came back"))))
