; The host says why it runs no such statement.
(test "refusals"
  (setup (worker-pool 1))
  (steps
    (click (button "Refusals"))
    (await-work)
    (expect-dump (window :width 360 :height 488
                   (vstack :views 1
                     (vstack :views 10
                       (button "Visit")
                       (button "Cells")
                       (button "Refusals")
                       (button "Limits")
                       (button "In a preparation")
                       (button "Endless query")
                       (button "Cancel")
                       (file-button "Open a database")
                       (button "Write beside a writer")
                       (text "Err(Refused(WrongParameterCount({ expected: 2, given: 1 })))\nErr(Refused(NotOneStatement))\nErr(Refused(BadUtf8))\nErr(Refused(ReturnsRows))\nErr(Refused(Forbidden))\nErr(Refused(Forbidden))\nErr(Closed)\nNot prepared: no such function: no_such_function")))))))
