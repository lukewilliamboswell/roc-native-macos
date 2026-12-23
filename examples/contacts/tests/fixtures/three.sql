-- three.db is made from this: sqlite3 three.db < three.sql
PRAGMA journal_mode = WAL;
CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT NOT NULL, company TEXT NOT NULL, email TEXT NOT NULL, phone TEXT NOT NULL, city TEXT NOT NULL, note TEXT NOT NULL, names TEXT NOT NULL, tags TEXT NOT NULL, family TEXT NOT NULL, given TEXT NOT NULL) STRICT;
CREATE INDEX people_by_name ON people (family, given);
CREATE INDEX people_by_company ON people (company COLLATE NOCASE);
CREATE INDEX people_by_city ON people (city COLLATE NOCASE);
CREATE TABLE imports (first INTEGER PRIMARY KEY, people INTEGER NOT NULL) STRICT;
INSERT INTO people VALUES
	(1, 'Ada Bell', 'Market Studio', '', '', 'Lisbon', '', '6:4:Bell5:3:Ada0:0:0:', '', 'bell', 'ada'),
	(2, 'Lin Park', 'Zebra Group', '', '', 'Vienna', '', '6:4:Park5:3:Lin0:0:0:', '', 'park', 'lin'),
	(3, 'Zoe Young', 'Acme Group', '', '', 'Lisbon', '', '7:5:Young5:3:Zoe0:0:0:', '', 'young', 'zoe');
PRAGMA user_version = 1;
