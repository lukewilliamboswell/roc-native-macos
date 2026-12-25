; Record a live request to the recorder's local HTTP server.
; Serve examples/release-explorer/tests/fixtures on port 8737 before replay.
(demo "Raw HTTP demo"
  (setup
    (live-effects))
  (steps
    (wait 900)
    (fill (text-field) "http://127.0.0.1:9/") (wait 500)
    (click (button "Fetch")) (wait 1600)
    (fill (text-field) "http://127.0.0.1:8737/roc-releases.json") (wait 600)
    (click (button "Fetch")) (wait 2500)))
