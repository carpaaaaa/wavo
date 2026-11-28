-- Chi ti segue, reazioni ai brani e registro delle playlist a più mani (28 novembre 2026).
-- npx wrangler d1 execute player --remote --config wrangler.produzione.jsonc --file migrations/2026-11-28-social-graph.sql
-- Le colonne nuove di users si aggiungono una volta sola; le tabelle e gli indici sono gli stessi di schema.sql.
ALTER TABLE users ADD COLUMN follow_policy TEXT NOT NULL DEFAULT 'everyone';
ALTER TABLE users ADD COLUMN show_follow_counts INTEGER NOT NULL DEFAULT 1;
ALTER TABLE users ADD COLUMN song_reactions TEXT NOT NULL DEFAULT 'friends';
ALTER TABLE users ADD COLUMN followers_count INTEGER NOT NULL DEFAULT 0;
ALTER TABLE users ADD COLUMN following_count INTEGER NOT NULL DEFAULT 0;

CREATE UNIQUE INDEX IF NOT EXISTS notifications_follow ON notifications (user_id) WHERE kind = 'follow' AND read_at IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS notifications_reaction ON notifications (user_id, ref) WHERE kind = 'song_reaction';

CREATE TABLE IF NOT EXISTS follows (
  follower_id TEXT NOT NULL,
  followee_id TEXT NOT NULL,
  created_at  INTEGER NOT NULL,
  PRIMARY KEY (follower_id, followee_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS follows_followee ON follows (followee_id, created_at DESC, follower_id);
CREATE INDEX IF NOT EXISTS follows_follower ON follows (follower_id, created_at DESC, followee_id);

CREATE TABLE IF NOT EXISTS song_reactions (
  target_id  TEXT NOT NULL,
  track_key  TEXT NOT NULL,
  reactor_id TEXT NOT NULL,
  emoji      TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (target_id, track_key, reactor_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS song_reactions_reactor ON song_reactions (reactor_id);
CREATE INDEX IF NOT EXISTS song_reactions_created ON song_reactions (created_at);

CREATE TABLE IF NOT EXISTS playlist_activity (
  playlist_id TEXT NOT NULL,
  seq         INTEGER NOT NULL,
  actor_id    TEXT,
  kind        TEXT NOT NULL,
  subject_id  TEXT,
  data        TEXT NOT NULL DEFAULT '{}',
  created_at  INTEGER NOT NULL,
  updated_at  INTEGER NOT NULL,
  PRIMARY KEY (playlist_id, seq)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS playlist_activity_actor ON playlist_activity (actor_id) WHERE actor_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS playlist_activity_subject ON playlist_activity (subject_id) WHERE subject_id IS NOT NULL;
