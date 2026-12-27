; The host turns a command down before it starts anything. A spec without live
; effects has no programs.
(test "refused"
  (setup (worker-pool 1))
  (steps
    (click (button "Refused"))
    (await-work)
    (expect-visible (text "Err(NotGranted)\nErr(NotGranted)\nErr(NotGranted)\nErr(InvalidArgument({ index: 1 }))\nErr(InvalidSetting)\nErr(InvalidSetting)\nErr(Unavailable(NoFixture))"))
    (expect-handles :process 0)))
