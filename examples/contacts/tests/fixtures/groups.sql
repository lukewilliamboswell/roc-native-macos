-- groups.db is made from this: sqlite3 groups.db < groups.sql
PRAGMA journal_mode = WAL;
CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT NOT NULL, company TEXT NOT NULL, email TEXT NOT NULL, phone TEXT NOT NULL, city TEXT NOT NULL, note TEXT NOT NULL, names TEXT NOT NULL, tags TEXT NOT NULL, family TEXT NOT NULL, given TEXT NOT NULL) STRICT;
CREATE INDEX people_by_name ON people (family, given);
CREATE INDEX people_by_company ON people (company COLLATE NOCASE);
CREATE INDEX people_by_city ON people (city COLLATE NOCASE);
CREATE TABLE imports (first INTEGER PRIMARY KEY, people INTEGER NOT NULL) STRICT;
INSERT INTO people VALUES
	(1, 'Ada Bell', 'Acme', '', '', 'Lisbon', '', '6:4:Bell5:3:Ada0:0:0:', '', 'bell', 'ada'),
	(2, 'Ben Hart', 'Acme', '', '', 'Lisbon', '', '6:4:Hart5:3:Ben0:0:0:', '', 'hart', 'ben'),
	(3, 'Cy Dunn', 'Acme', '', '', 'Lisbon', '', '6:4:Dunn4:2:Cy0:0:0:', '', 'dunn', 'cy'),
	(4, 'Di Fox', 'acme', '', '', 'Lisbon', '', '5:3:Fox4:2:Di0:0:0:', '', 'fox', 'di'),
	(5, 'Oda Pike', 'Orchard', '', '', 'Lisbon', '', '6:4:Pike5:3:Oda0:0:0:', '', 'pike', 'oda'),
	(6, 'Una Wray', 'Orchard', '', '', 'Lisbon', '', '6:4:Wray5:3:Una0:0:0:', '', 'wray', 'una');
PRAGMA user_version = 1;
