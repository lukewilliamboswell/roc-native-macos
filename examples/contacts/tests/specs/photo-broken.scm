; A photo in the book that macOS can't show gets a grey symbol, and the window says so.
(test "photo-broken"
  (setup (worker-pool 1) (database "book" "tests/fixtures/broken-photo.db"))
  (steps
    (await-work)
    (select (list-row "Ada A. Liskov"))
    (await-work)
    (expect-tree (image 1) (file-image :missing #t :width 64 :height 64 :scaling fill))
    (expect-visible (text "macOS can’t show the photo of Ada A. Liskov. Choose another one in the card."))))
