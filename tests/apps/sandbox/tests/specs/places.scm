; The app's own database, a sort that needs a temporary file, a file that a job
; built and stored, and files that a person gave, read, stored, opened as a
; database, saved and read again, and a server on this Mac. Every line is the same in the App Sandbox.
(test "places"
  (setup (live-effects tcp))
  (steps
    (click (button "Look at Own Places"))
    (await-work)
    (expect-visible (text "Own database: written\nLarge sort: [[Int(40000)]]\nBuilt and stored: built in a job"))
    (click (button "Ask Local Server"))
    (await-work)
    (files "assets/note.txt" "assets/journal.db" "assets/log.db")
    (await-work)
    (expect-visible (text "Own database: written\nLarge sort: [[Int(40000)]]\nBuilt and stored: built in a job\nLocal server: hello\nGiven 3, refused 0\nnote.txt read: a note from a person\nnote.txt stored: 21 bytes\njournal.db read: 1024 bytes\njournal.db stored: 1024 bytes\njournal.db as a database: [[Text(\"From a file\")]]\nlog.db read: 1024 bytes\nlog.db stored: 1024 bytes\nlog.db as a database: [[Text(\"From a file\")]]"))
    (click (button "Look Again"))
    (await-work)
    (click (button "Save First File…"))
    (save-file-at "copy.txt")
    (await-work)
    (expect-saved-text "copy.txt" "a note from a person\n")
    (click (button "Save First File…"))
    (save-file-at "copy.txt")
    (await-work)
    (expect-saved-text "copy.txt" "a note from a person\n")
    (expect-visible (text "Own database: written\nLarge sort: [[Int(40000)]]\nBuilt and stored: built in a job\nLocal server: hello\nGiven 3, refused 0\nnote.txt read: a note from a person\nnote.txt stored: 21 bytes\njournal.db read: 1024 bytes\njournal.db stored: 1024 bytes\njournal.db as a database: [[Text(\"From a file\")]]\nlog.db read: 1024 bytes\nlog.db stored: 1024 bytes\nlog.db as a database: [[Text(\"From a file\")]]\nnote.txt read: a note from a person\nnote.txt stored: 21 bytes\njournal.db read: 1024 bytes\njournal.db stored: 1024 bytes\njournal.db as a database: [[Text(\"From a file\")]]\nlog.db read: 1024 bytes\nlog.db stored: 1024 bytes\nlog.db as a database: [[Text(\"From a file\")]]\nSaved copy.txt: a note from a person\nSaved copy.txt: a note from a person"))))
