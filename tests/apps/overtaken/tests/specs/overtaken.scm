; A slow search is overtaken by a newer one. The line that shows whatever came last
; then shows the old results, so a spec can find an app with this fault. The line that
; checks what was asked keeps the right ones.
(test "overtaken"
  (setup (worker-pool 2) (hold-answers))
  (steps
    (fill (text-field "Search") "a")
    (fill (text-field "Search") "ab")
    (await-work 2)
    ; The key and one answer.
    (expect-work (roc-turn = 2))
    (expect-visible (text "Came last: Results for ab"))
    (expect-visible (text "For this text: Results for ab"))
    (await-work)
    (expect-visible (text "Came last: Results for a"))
    (expect-visible (text "For this text: Results for ab"))))
