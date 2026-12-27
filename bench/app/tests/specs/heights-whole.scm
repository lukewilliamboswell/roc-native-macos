; The same as `heights`, in a list that has every row and not a window of them.
; Each row costs the page more, so the list is shorter, and still longer than a
; block of 301 rows, which is what AppKit asks for at once. It asks for one when the
; list enters its window, and for it again once the first row is measured.
(test "heights-whole"
  (setup
    (local-storage "bench-scenario" "heights-whole")
    (sizes "bench-size" 400 1600 6400))
  (limits
    (growth 2 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (expect-growth linear)
    (expect-work (row-height >= 1) (row-height <= 700))
    (click (button "Change one"))
    (expect-growth constant)
    (expect-work (row-height >= 1) (row-height <= 60))
    (window-size 700 640)
    (window-size 1300 640)
    (expect-growth constant)
    (expect-work (row-height >= 1) (row-height <= 301))
    (click (button "Add a page"))
    (expect-growth linear)
    (expect-work (row-height <= 301))
    (scroll (list 1) 200)
    (expect-growth constant)
    (expect-work (row-height >= 1) (row-height <= 301))))
