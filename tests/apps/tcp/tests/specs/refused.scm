; The host turns a connect down before it looks for the server. A spec without
; live effects has no network.
(test "refused"
  (setup (worker-pool 1))
  (steps
    (click (button "Refused"))
    (await-work)
    (expect-visible (text "Err(NotGranted)\nErr(NotGranted)\nErr(InvalidEndpoint)\nErr(InvalidEndpoint)\nErr(Unavailable(NoFixture))"))
    (expect-handles :connection 0)))
