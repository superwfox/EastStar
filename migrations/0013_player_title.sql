CREATE TABLE player_titles (
  uid TEXT PRIMARY KEY REFERENCES players(uid) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(CAST(title AS BLOB)) <= 15)
) STRICT;
