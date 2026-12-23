-- edited-import.db is made from this: sqlite3 edited-import.db < edited-import.sql
-- A book that was begun beside a damaged one. Kit came with an import into the damaged
-- book and was saved here from a card that was still open, so no import is noted. The
-- id is the one that the first job of a spec draws, so the page's next import has it.
PRAGMA page_size = 512;
PRAGMA journal_mode = WAL;
CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT NOT NULL, company TEXT NOT NULL, email TEXT NOT NULL, phone TEXT NOT NULL, city TEXT NOT NULL, note TEXT NOT NULL, names TEXT NOT NULL, tags TEXT NOT NULL, family TEXT NOT NULL, given TEXT NOT NULL) STRICT;
CREATE INDEX people_by_name ON people (family, given);
CREATE INDEX people_by_company ON people (company COLLATE NOCASE);
CREATE INDEX people_by_city ON people (city COLLATE NOCASE);
CREATE TABLE imports (first INTEGER PRIMARY KEY, people INTEGER NOT NULL) STRICT;
INSERT INTO people VALUES
	(1, 'Ada Bell', '', '', '', '', '', '6:4:Bell5:3:Ada0:0:0:', '', 'bell', 'ada'),
	(64565302844896748, 'Kit Moss', '', '', '', '', '', '6:4:Moss5:3:Kit0:0:0:', '', 'moss', 'kit'),
	(2, 'Zoe Young', '', '', '', '', '', '7:5:Young5:3:Zoe0:0:0:', '', 'young', 'zoe');
PRAGMA user_version = 1;
