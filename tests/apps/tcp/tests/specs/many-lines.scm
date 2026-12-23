; The server cuts its lines anywhere. No byte is searched twice.
(test "many-lines"
  (setup (worker-pool 1) (live-effects tcp))
  (steps
    (click (button "Many lines"))
    (await-work)
    (expect-visible (text "1000 lines of 39000 bytes"))
    (expect-work (tcp-receive-bytes = 40000) (tcp-line-search-bytes = 40000))))
