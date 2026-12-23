; The host says why it runs no such statement.
(test "refusals"
  (setup (worker-pool 1))
  (steps
    (click (button "Refusals"))
    (await-work)
    (expect-visible (text "Err(Refused(WrongParameterCount({ expected: 2, given: 1 })))\nErr(Refused(NotOneStatement))\nErr(Refused(BadUtf8))\nErr(Refused(ReturnsRows))\nErr(Refused(Forbidden))\nErr(Refused(Forbidden))\nErr(Closed)\nNot prepared: no such function: no_such_function"))))
