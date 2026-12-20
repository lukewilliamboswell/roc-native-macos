; Record dropping and inspecting files, then clearing the list.
; Used by scripts/record_demos.roc.
(demo "file-inspector demo"
  (setup
    (live-effects))
  (steps
    (wait 900)
    (drop "tests/fixtures/hello.txt") (wait 800)
    (drop "tests/fixtures/hello.txt") (wait 1000)
    (click (button "Inspect" 1)) (wait 2800)
    (click (button "Clear")) (wait 1200)))
