; Compare one download, then verify a folder of releases by name.
(demo "demo"
  (setup (live-effects))
  (steps
    (window-size 765 650)
    (wait 700)
    (drop "tests/fixtures/Guide.txt")
    (wait 900)
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (wait 1200)
    (click (button "Clear"))
    (wait 600)
    (drop "tests/fixtures/Archive.txt" "tests/fixtures/revised/Guide.txt" "tests/fixtures/Notes.txt" "tests/fixtures/Map.txt" "tests/fixtures/SHA256SUMS")
    (wait 2300)))
