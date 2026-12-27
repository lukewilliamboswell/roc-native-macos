; One job reads a table to its end and writes to another one.
(test "copy"
  (setup (worker-pool 1))
  (steps
    (click (button "Copy"))
    (await-work)
    (expect-visible (text "1000 added, 1000 read\n[[Int(500), Text(\"Person 500\")], [Int(1000), Text(\"Person 1000\")]]"))
    (expect-handles :database 0 :rows 0)))
