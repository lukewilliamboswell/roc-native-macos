; New records make the list forget which rows are selected, but the app keeps
; the ones it has. The list then reads its way to both ends of the block
; that a range starts in, however long that is.
(test "paged-long"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000"))
  (steps
    (await-work)
    (select (list-row "Record 2"))
    (select (list-row 1000) :shift)
    (await-work)
    (expect-visible (text "998 selected"))
    (click (button "Change Records"))
    (await-work)
    (expect-visible (text "998 selected"))
    (scroll 0)
    (await-work)
    ; Out and in again, so that the next range starts here.
    (select (list-row "Record 5") :command)
    (expect-visible (text "997 selected"))
    (select (list-row "Record 5") :command)
    (expect-visible (text "998 selected"))
    (focus (list "Records"))
    ; The first press only finds the end that moves. The second one moves it.
    (press "shift+ArrowDown")
    (press "shift+ArrowDown")
    (await-work)
    (expect-visible (text "999 selected"))
    (expect-visible (list-row "Record 1000"))
    ; The same for a click, from the other end.
    (click (button "Change Records"))
    (await-work)
    (select (list-row "Record 990") :command)
    (select (list-row "Record 990") :command)
    (select (list-row "Record 993") :shift)
    (await-work)
    (expect-visible (text "4 selected"))
    (expect-work (input-ignored = 0))))
