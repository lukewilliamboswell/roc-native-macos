-- requests.db is made from this: sqlite3 requests.db < requests.sql
CREATE TABLE requests (id INTEGER PRIMARY KEY, method TEXT NOT NULL, ms REAL, body BLOB);
INSERT INTO requests VALUES (1, 'GET', 12.5, NULL), (2, 'POST', 0.25, x'00ff'), (3, 'PUT', 7.0, x'');
