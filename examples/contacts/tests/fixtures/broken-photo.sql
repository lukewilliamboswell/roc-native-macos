-- broken-photo.db is made from this: sqlite3 broken-photo.db < broken-photo.sql
PRAGMA journal_mode = WAL;
CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT NOT NULL, company TEXT NOT NULL, email TEXT NOT NULL, phone TEXT NOT NULL, city TEXT NOT NULL, note TEXT NOT NULL, names TEXT NOT NULL, tags TEXT NOT NULL, family TEXT NOT NULL, given TEXT NOT NULL) STRICT;
CREATE INDEX people_by_name ON people (family, given);
CREATE INDEX people_by_company ON people (company COLLATE NOCASE);
CREATE INDEX people_by_city ON people (city COLLATE NOCASE);
CREATE TABLE imports (first INTEGER PRIMARY KEY, people INTEGER NOT NULL) STRICT;
INSERT INTO people VALUES
	(1, 'Ada A. Liskov', 'Computing Group', 'ada@example.com', '', 'Boston', '', '8:6:Liskov8:6:Ada A.0:0:0:', '', 'liskov', 'ada a.');
CREATE TABLE photos (person INTEGER PRIMARY KEY REFERENCES people (id) ON DELETE CASCADE, picture BLOB NOT NULL) STRICT;
INSERT INTO photos VALUES (1, CAST('no picture' AS BLOB));
PRAGMA user_version = 2;
