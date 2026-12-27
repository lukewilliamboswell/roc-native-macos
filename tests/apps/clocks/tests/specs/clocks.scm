; A job's clocks start at the spec's time. Only advance-time ends its sleeps,
; and each read moves them on a little, so every run reads the same, random
; bytes included.
(test "clocks"
  (setup (worker-pool 1) (initial-time 1000))
  (steps
    (click (button "Read"))
    (advance-time 10)
    (await-work)
    (expect-dump (window :width 360 :height 332
                   (vstack :views 1
                     (vstack :views 8
                       (button "Read")
                       (button "Since")
                       (button "Until 5 ms")
                       (button "Limits")
                       (button "In a preparation")
                       (button "Chain")
                       (button "Stamp")
                       (text "wall Ok(1000)\nslept Ok(10) ms\nOk([229, 97, 204, 4])\nOk([226, 181, 236, 6])")))))
    (click (button "Since"))
    (await-work)
    (expect-dump (window :width 360 :height 284
                   (vstack :views 1
                     (vstack :views 8
                       (button "Read")
                       (button "Since")
                       (button "Until 5 ms")
                       (button "Limits")
                       (button "In a preparation")
                       (button "Chain")
                       (button "Stamp")
                       (text "since then Ok(0)")))))
    (advance-time 490)
    (click (button "Read"))
    (advance-time 10)
    (await-work)
    (expect-dump (window :width 360 :height 332
                   (vstack :views 1
                     (vstack :views 8
                       (button "Read")
                       (button "Since")
                       (button "Until 5 ms")
                       (button "Limits")
                       (button "In a preparation")
                       (button "Chain")
                       (button "Stamp")
                       (text "wall Ok(1500)\nslept Ok(10) ms\nOk([249, 191, 106, 47])\nOk([9, 154, 122, 139])")))))
    (click (button "Until 5 ms"))
    (await-work)
    (expect-dump (window :width 360 :height 284
                   (vstack :views 1
                     (vstack :views 8
                       (button "Read")
                       (button "Since")
                       (button "Until 5 ms")
                       (button "Limits")
                       (button "In a preparation")
                       (button "Chain")
                       (button "Stamp")
                       (text "5 ms passed after 4997 reads")))))
    (click (button "Limits"))
    (await-work)
    (expect-dump (window :width 360 :height 316
                   (vstack :views 1
                     (vstack :views 8
                       (button "Read")
                       (button "Since")
                       (button "Until 5 ms")
                       (button "Limits")
                       (button "In a preparation")
                       (button "Chain")
                       (button "Stamp")
                       (text "Ok([])\nOk(65536)\nErr(TooLarge)")))))
    (click (button "In a preparation"))
    (await-work)
    (expect-dump (window :width 360 :height 316
                   (vstack :views 1
                     (vstack :views 8
                       (button "Read")
                       (button "Since")
                       (button "Until 5 ms")
                       (button "Limits")
                       (button "In a preparation")
                       (button "Chain")
                       (button "Stamp")
                       (text "Err(WrongContext)\nErr(WrongContext)\nErr(WrongContext)")))))
    (click (button "Chain"))
    (await-work)
    (expect-dump (window :width 360 :height 284
                   (vstack :views 1
                     (vstack :views 8
                       (button "Read")
                       (button "Since")
                       (button "Until 5 ms")
                       (button "Limits")
                       (button "In a preparation")
                       (button "Chain")
                       (button "Stamp")
                       (text "Ok([249, 249, 246, 153])")))))
    ; A stream's update carries a mark that is ahead of the clock, and the job
    ; that measures from it starts no earlier.
    (click (button "Stamp"))
    (await-work)
    (expect-visible (text "since then Ok(0)"))
    (advance-time 10)
    (await-work)
    ; A reload draws on, so an app can't get the same bytes twice.
    (reload)
    (click (button "Read"))
    (advance-time 10)
    (await-work)
    (expect-dump (window :width 360 :height 332
                   (vstack :views 1
                     (vstack :views 8
                       (button "Read")
                       (button "Since")
                       (button "Until 5 ms")
                       (button "Limits")
                       (button "In a preparation")
                       (button "Chain")
                       (button "Stamp")
                       (text "wall Ok(1530)\nslept Ok(10) ms\nOk([1, 119, 110, 203])\nOk([164, 45, 37, 213])")))))))
