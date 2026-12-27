; A pasted picture goes on a new contact.
(test "photo-paste"
  (setup (worker-pool 1) (database "book" "tests/fixtures/one.db"))
  (steps
    (await-work)
    (press "cmd+n")
    (fill (text-field "Name") "Grace Hopper")
    (copy-pictures "tests/fixtures/photo.jpg")
    (press "cmd+v")
    (await-work)
    (expect-visible (image "Photo of Grace Hopper"))
    (click (button "Save"))
    (await-work)
    (reload)
    (await-work)
    (select (list-row "Grace Hopper"))
    (await-work)
    (expect-tree (image 1) (file-image :pixels 32x64 :width 64 :height 64 :scaling fill))))
