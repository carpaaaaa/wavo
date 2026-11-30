-- «Year in music» condiviso sul profilo (src/recaps.js). Tabella nuova: niente da cambiare in quelle che ci sono.
CREATE TABLE IF NOT EXISTS recaps (
  user_id    TEXT PRIMARY KEY,
  data       TEXT NOT NULL,
  visibility TEXT NOT NULL,
  image      TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
