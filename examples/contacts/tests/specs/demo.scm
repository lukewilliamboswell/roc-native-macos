; Record filtering contacts and opening the detail pane.
; Used by scripts/record_demos.roc.
(demo "contacts demo"
  (setup
    (live-effects))
  (steps
    (wait 1000)
    (fill (search-field "Search contacts") "a") (wait 150) (fill (search-field "Search contacts") "ad") (wait 150) (fill (search-field "Search contacts") "ada") (wait 700)
    (select (list-row "Ada A. Lovelace")) (wait 900)
    (select (list-row "Ada A. Turing")) (wait 900)
    (select (list-row "Ada A. Liskov")) (wait 1000)
    (fill (search-field "Search contacts") "ada l") (wait 150) (fill (search-field "Search contacts") "ada li") (wait 150) (fill (search-field "Search contacts") "ada lis") (wait 1200)
    (clear (search-field "Search contacts")) (wait 1200)))
