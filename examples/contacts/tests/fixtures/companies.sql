-- companies.db is made from this: sqlite3 companies.db < companies.sql
PRAGMA journal_mode = WAL;
CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT NOT NULL, company TEXT NOT NULL, email TEXT NOT NULL, phone TEXT NOT NULL, city TEXT NOT NULL, note TEXT NOT NULL, names TEXT NOT NULL, tags TEXT NOT NULL, family TEXT NOT NULL, given TEXT NOT NULL) STRICT;
CREATE INDEX people_by_name ON people (family, given);
CREATE INDEX people_by_company ON people (company COLLATE NOCASE);
CREATE INDEX people_by_city ON people (city COLLATE NOCASE);
CREATE TABLE imports (first INTEGER PRIMARY KEY, people INTEGER NOT NULL) STRICT;
-- Company 100 to 203 have three people each, and Zebra has four.
WITH RECURSIVE n (i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < 315)
INSERT INTO people SELECT
	i + 1,
	printf('Pat P%03d', i),
	CASE WHEN i < 312 THEN printf('Company %03d', 100 + i / 3) ELSE 'Zebra' END,
	'', '', 'Lisbon', '',
	printf('6:4:P%03d5:3:Pat0:0:0:', i),
	'',
	printf('p%03d', i),
	'pat'
FROM n;
PRAGMA user_version = 1;
