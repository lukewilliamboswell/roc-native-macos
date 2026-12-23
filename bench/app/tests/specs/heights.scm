; AppKit asks for the heights of the rows near those in sight. It must not ask
; for more in a longer list, when a row changes, when all rows get another width
; or when rows are added. AppKit asks in blocks of 301 rows, whatever the list has:
; two when the list opens and one when rows are added. The size of a block is
; AppKit's own.
(test "heights"
  (setup
    (local-storage "bench-scenario" "heights")
    (sizes "bench-size" 1000 8000 64000))
  (limits
    (growth 2 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (expect-growth linear)
    (expect-work (row-height >= 1) (row-height <= 602))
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
