; A picture has 60 pieces, one for each of 20 bands in 3 passes, and its backdrop has
; 20. Pieces that arrive together share a turn, so 7 streams never cost more turns than
; their pieces and ends. A key that comes while a picture is drawn has a turn of its own, and that
; turn stays small because a stream is asked for with a few numbers. So has one that
; comes when the coarse picture is there and the sharper bands are not.
(test "stream"
  (setup (worker-pool 4))
  (expect-jobs :cancelled 13)
  (steps
    (await-work)
    (expect-work (update-sent = 80) (update-given = 80) (update-wait = 0) (roc-turn <= 87))
    (hold-answers)
    (choose (dropdown) "Seahorse Valley")
    (expect-work (roc-turn = 1))
    (mark-metrics)
    (press "ArrowRight" :heard true)
    (expect-allocations-at-most :dev 659)
    (expect-work (roc-turn = 1) (update-given = 0))
    ; The key and the coarse picture have a turn each, and nothing sharper is there.
    ; Pan again.
    (await-work 1)
    (expect-work (roc-turn = 2) (update-given = 20))
    (expect-visible (text "Sharpening…"))
    (press "ArrowRight" :heard true)
    (expect-work (roc-turn = 1) (update-given = 0))
    (expect-visible (text "Drawing preview…"))
    (await-work)
    (expect-text (dropdown) "")
    (expect-visible (text "Drawn in 3 passes and 0 ms of work"))
    (expect-work (update-given = 80))))
