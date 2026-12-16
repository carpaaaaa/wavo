-- Account, profili, amicizie, ascolti, libreria, playlist, notifiche e registro delle stanze (Cloudflare D1).
-- Tempi in millisecondi dall'epoch Unix. I token si salvano solo come SHA-256 esadecimale.
-- Le immagini stanno in R2 (binding MEDIA); lo stato vivo delle stanze nel Durable Object JamRoom.

CREATE TABLE IF NOT EXISTS users (
  id              TEXT PRIMARY KEY,
  email           TEXT UNIQUE,                   -- minuscolo; null per chi è entrato con Discord senza un'email verificata
  email_verified  INTEGER NOT NULL DEFAULT 0,    -- 0 finché non arriva il codice: fino ad allora non si entra
  password_hash   TEXT,                          -- pbkdf2$<iterazioni>$<sale b64>$<hash b64>; null per chi è entrato solo con Discord
  discord_id      TEXT UNIQUE,                   -- id dell'account Discord collegato
  discord_username TEXT,
  google_sub      TEXT,                          -- id dell'account Google collegato (sub dell'id_token); unico, vedi users_google_sub
  needs_handle_review INTEGER NOT NULL DEFAULT 0, -- handle scelto dal server (account nato da Discord): il primo cambio non conta
  handle          TEXT NOT NULL UNIQUE,          -- minuscolo, senza @
  display_name    TEXT NOT NULL,
  name_key        TEXT NOT NULL,                 -- display_name in minuscolo, per la ricerca
  language        TEXT NOT NULL DEFAULT 'en',    -- lingua delle email: en o it
  bio             TEXT NOT NULL DEFAULT '',
  pronouns        TEXT NOT NULL DEFAULT '',
  location        TEXT NOT NULL DEFAULT '',
  accent          TEXT,                          -- #RRGGBB
  banner_color    TEXT,                          -- #RRGGBB, quando non c'è l'immagine
  avatar          TEXT,                          -- JSON { key, type, animated }, la riga vera sta in media
  banner          TEXT,                          -- come avatar
  background      TEXT,                          -- come avatar: l'immagine dietro a tutta la pagina del profilo
  card            TEXT,                          -- JSON { opacity, blur }: come la scheda sta sopra lo sfondo
  plate           TEXT,                          -- JSON { style }: il bordo della scheda (gold, shadow, neon), bonus dei membri (src/perks.js)
  name_effect     TEXT,                          -- none, glow, gradient, shimmer o typewriter (null = none)
  avatar_ring     TEXT,                          -- JSON { color, style, decoration? }
  anthem          TEXT,                          -- istantanea del brano scelto come canzone del profilo, JSON
  status          TEXT,                          -- JSON { emoji, text, expires_at }
  note            TEXT,                          -- JSON { text, expires_at, created_at }: la nota veloce, dura 24 ore e la vedono solo gli amici
  showcase        TEXT NOT NULL DEFAULT '[]',    -- JSON, fino a 6 cose in vetrina
  links           TEXT NOT NULL DEFAULT '[]',    -- JSON, fino a 6 { kind, url, label? }
  share_listening TEXT NOT NULL DEFAULT 'friends' CHECK (share_listening IN ('friends', 'off')),
  private_until   INTEGER,                       -- sessione privata fino a questo istante
  friend_requests TEXT NOT NULL DEFAULT 'everyone' CHECK (friend_requests IN ('everyone', 'friends_of_friends', 'nobody')),
  discoverable    INTEGER NOT NULL DEFAULT 1,
  show_playlists  INTEGER NOT NULL DEFAULT 1,
  leaderboard     INTEGER NOT NULL DEFAULT 1,    -- 0: mai in classifica e nessun badge di stagione
  show_views      INTEGER NOT NULL DEFAULT 1,    -- 0: il numero di visite al profilo lo vede solo chi lo possiede
  show_discord    INTEGER NOT NULL DEFAULT 0,    -- 1: il nome utente Discord si vede nel profilo pubblico
  share_taste     INTEGER NOT NULL DEFAULT 0,    -- 1: la sintesi dei gusti (taste) si vede agli amici (src/taste.js); gli account nuovi nascono con 1
  taste           TEXT,                          -- JSON { top_artists, top_genres, updated_at }; null se non condivisa
  views           INTEGER NOT NULL DEFAULT 0,    -- visite al profilo: una per visitatore al giorno
  theme           TEXT,                          -- JSON { colors: [#RRGGBB, ...], angle, font?, mix? }: la sfumatura dietro al profilo
  featured_badges TEXT NOT NULL DEFAULT '[]',    -- JSON, fino a 6 { id, season? } da mostrare per primi
  -- Chi segue chi (src/follows.js). Senza CHECK apposta: i valori si controllano nel codice, e una colonna aggiunta con
  -- ALTER TABLE (migrations/2026-11-28-social-graph.sql) non può averne.
  follow_policy   TEXT NOT NULL DEFAULT 'everyone', -- everyone o nobody: chi può cominciare a seguirmi
  show_follow_counts INTEGER NOT NULL DEFAULT 1, -- 0: numeri e liste di chi mi segue e di chi seguo li vedo solo io
  song_reactions  TEXT NOT NULL DEFAULT 'friends', -- friends, followers (amici e chi mi segue) o off: chi può reagire a quello che ascolto
  listen_along    TEXT NOT NULL DEFAULT 'friends', -- everyone, friends_followers, friends o off: chi può seguire la mia sessione (src/session.js)
  taste_audience  TEXT NOT NULL DEFAULT 'friends', -- friends o everyone: a chi si mostra la sintesi dei gusti, se share_taste è acceso
  followers_count INTEGER NOT NULL DEFAULT 0,    -- quante persone mi seguono (si aggiorna insieme alla riga in follows)
  following_count INTEGER NOT NULL DEFAULT 0,    -- quante persone seguo
  created_at      INTEGER NOT NULL,
  updated_at      INTEGER NOT NULL
);
-- Unico come discord_id, ma come indice: una colonna aggiunta con ALTER TABLE non può avere UNIQUE (migrations/).
CREATE UNIQUE INDEX IF NOT EXISTS users_google_sub ON users (google_sub);
CREATE INDEX IF NOT EXISTS users_name ON users (name_key);

-- Una riga per dispositivo collegato (token ses_). Scade dopo 90 giorni senza uso; ogni uso sposta la scadenza.
CREATE TABLE IF NOT EXISTS sessions (
  id           TEXT PRIMARY KEY,
  user_id      TEXT NOT NULL,
  token_hash   TEXT UNIQUE NOT NULL,
  device       TEXT,
  created_at   INTEGER NOT NULL,
  last_used_at INTEGER NOT NULL,
  expires_at   INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS sessions_user ON sessions (user_id, last_used_at);

-- Tentativi falliti: errori contati, poi 15 minuti di blocco. Chiavi: "login:<sha256 di email o handle>:<rete>"
-- (5 errori), "login:<sha256>" (20, da qualunque rete), "ip:<rete>" (30, su qualunque account), "user:<id>"
-- (password per eliminare l'account, 5). Quello che scrive chi non è entrato non si salva mai in chiaro.
CREATE TABLE IF NOT EXISTS login_attempts (
  key          TEXT PRIMARY KEY,
  failures     INTEGER NOT NULL,
  locked_until INTEGER,
  updated_at   INTEGER NOT NULL
);

-- Contatori a finestra fissa: registrazioni e codici per rete, codici al giorno per indirizzo, cambi di handle.
-- count vale fino a reset_at; le righe scadute si cancellano ogni ora.
CREATE TABLE IF NOT EXISTS rate_limits (
  key      TEXT PRIMARY KEY,
  count    INTEGER NOT NULL,
  reset_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS rate_limits_reset ON rate_limits (reset_at);

-- Codici di 6 cifre per email: uno per utente e scopo (verify = conferma dell'indirizzo, reset = password nuova),
-- salvato come hash, valido 15 minuti, al massimo 5 tentativi.
CREATE TABLE IF NOT EXISTS email_codes (
  user_id    TEXT NOT NULL,
  purpose    TEXT NOT NULL CHECK (purpose IN ('verify', 'reset')),
  code_hash  TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  attempts   INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, purpose)
);

-- Handle lasciati: restano di chi li aveva fino a `until` (14 giorni), poi tornano liberi.
CREATE TABLE IF NOT EXISTS handle_holds (
  handle  TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  until   INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS handle_holds_user ON handle_holds (user_id);

-- Registro delle immagini in R2: serve al tetto per account (somma di size) e a cancellarle tutte con l'account.
-- kind: avatar, banner, background (lo sfondo del profilo) o cover (la copertina di una playlist, sempre del
-- proprietario della playlist).
CREATE TABLE IF NOT EXISTS media (
  key        TEXT PRIMARY KEY,               -- chiave casuale in R2, anche nell'indirizzo /v1/media/<key>
  user_id    TEXT NOT NULL,
  kind       TEXT NOT NULL,
  type       TEXT NOT NULL,                  -- image/png, image/jpeg, image/webp o image/gif, dai primi byte
  size       INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS media_user ON media (user_id);

-- Amicizie: due righe per coppia (una per verso), così "i miei amici" è una lettura sola sulla chiave.
CREATE TABLE IF NOT EXISTS friends (
  user_id    TEXT NOT NULL,
  friend_id  TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, friend_id)
);

CREATE TABLE IF NOT EXISTS friend_requests (
  id         TEXT PRIMARY KEY,
  from_id    TEXT NOT NULL,
  to_id      TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  UNIQUE (from_id, to_id)
);
CREATE INDEX IF NOT EXISTS friend_requests_to ON friend_requests (to_id, created_at);

-- Blocchi: chi blocca e chi è bloccato non vedono più nulla l'uno dell'altro.
CREATE TABLE IF NOT EXISTS blocks (
  user_id    TEXT NOT NULL,
  blocked_id TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, blocked_id)
);
CREATE INDEX IF NOT EXISTS blocks_blocked ON blocks (blocked_id);

-- Cosa sta ascoltando ognuno: una riga per utente, solo se condivide (share_listening = friends e nessuna
-- sessione privata). Con la condivisione spenta la riga non esiste.
CREATE TABLE IF NOT EXISTS presence (
  user_id     TEXT PRIMARY KEY,
  track       TEXT NOT NULL,                 -- istantanea del brano, JSON
  position_ms INTEGER NOT NULL DEFAULT 0,
  playing     INTEGER NOT NULL DEFAULT 1,
  context     TEXT,                          -- JSON { kind, id?, name? }
  updated_at  INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS presence_updated ON presence (updated_at);

-- Chi sta seguendo la sessione di chi (src/session.js): una riga per ascoltatore, che si rinnova mentre ascolta. Vale
-- «in ascolto» solo se seen_at è recente; le righe vecchie le toglie la pulizia di ogni ora.
CREATE TABLE IF NOT EXISTS listeners (
  host_id     TEXT NOT NULL,                 -- chi viene ascoltato
  listener_id TEXT NOT NULL,                 -- chi ascolta
  started_at  INTEGER NOT NULL,              -- da quando ascolta senza interruzioni
  seen_at     INTEGER NOT NULL,              -- l'ultima volta che ha chiesto la sessione
  PRIMARY KEY (host_id, listener_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS listeners_listener ON listeners (listener_id);
CREATE INDEX IF NOT EXISTS listeners_seen ON listeners (seen_at);

-- Libreria: brani piaciuti, album salvati, artisti seguiti. Le righe tolte restano 90 giorni come segnaposto
-- (removed = 1, senza dati) per dire agli altri dispositivi che non ci sono più.
CREATE TABLE IF NOT EXISTS library (
  user_id    TEXT NOT NULL,
  kind       TEXT NOT NULL CHECK (kind IN ('track', 'album', 'artist')),
  key        TEXT NOT NULL,
  data       TEXT NOT NULL,                  -- istantanea, JSON
  added_at   INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  removed    INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (user_id, kind, key)
);
CREATE INDEX IF NOT EXISTS library_updated ON library (user_id, updated_at, kind, key);
CREATE INDEX IF NOT EXISTS library_removed ON library (updated_at) WHERE removed = 1;

CREATE TABLE IF NOT EXISTS playlists (
  id            TEXT PRIMARY KEY,
  owner_id      TEXT NOT NULL,
  name          TEXT NOT NULL,
  description   TEXT NOT NULL DEFAULT '',
  visibility    TEXT NOT NULL DEFAULT 'private' CHECK (visibility IN ('private', 'link', 'public')),
  collaborative INTEGER NOT NULL DEFAULT 0,
  accent        TEXT,
  pinned        INTEGER NOT NULL DEFAULT 0,  -- in cima all'elenco del proprietario
  cover         TEXT,                        -- JSON { key, type, animated }, la riga vera sta in media
  item_count    INTEGER NOT NULL DEFAULT 0,
  followers     INTEGER NOT NULL DEFAULT 0,
  created_at    INTEGER NOT NULL,
  updated_at    INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS playlists_owner ON playlists (owner_id, updated_at);
-- La scoperta (src/discover.js): solo le pubbliche, nell'ordine in cui si mostrano.
CREATE INDEX IF NOT EXISTS playlists_public ON playlists (followers DESC, updated_at DESC, id) WHERE visibility = 'public';

-- Brani di una playlist. position è un numero con la virgola: spostare o inserire in mezzo cambia una riga sola
-- (la media fra i due vicini); quando lo spazio finisce la playlist si rinumera.
CREATE TABLE IF NOT EXISTS playlist_items (
  id          TEXT PRIMARY KEY,
  playlist_id TEXT NOT NULL,
  position    REAL NOT NULL,
  track       TEXT NOT NULL,                 -- istantanea del brano, JSON
  added_by    TEXT,                          -- null se l'account di chi l'ha aggiunto non c'è più
  added_at    INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS playlist_items_order ON playlist_items (playlist_id, position, id);
-- Serve solo a togliere il nome di chi elimina l'account dai brani che aveva aggiunto alle playlist degli altri.
CREATE INDEX IF NOT EXISTS playlist_items_by ON playlist_items (added_by);

CREATE TABLE IF NOT EXISTS playlist_collaborators (
  playlist_id TEXT NOT NULL,
  user_id     TEXT NOT NULL,
  created_at  INTEGER NOT NULL,
  PRIMARY KEY (playlist_id, user_id)
);
CREATE INDEX IF NOT EXISTS playlist_collaborators_user ON playlist_collaborators (user_id);

CREATE TABLE IF NOT EXISTS playlist_follows (
  playlist_id TEXT NOT NULL,
  user_id     TEXT NOT NULL,
  created_at  INTEGER NOT NULL,
  PRIMARY KEY (playlist_id, user_id)
);
CREATE INDEX IF NOT EXISTS playlist_follows_user ON playlist_follows (user_id);

-- Notifiche. kind: friend_request (ref = id della richiesta), friend_accepted, jam_invite (ref = codice della
-- stanza), playlist_invite (ref = id della playlist). Una notifica legata a qualcosa sparisce con quella cosa.
CREATE TABLE IF NOT EXISTS notifications (
  id         TEXT PRIMARY KEY,
  user_id    TEXT NOT NULL,                  -- chi la riceve
  kind       TEXT NOT NULL,
  from_id    TEXT,                           -- chi l'ha fatta nascere
  ref        TEXT,
  data       TEXT NOT NULL DEFAULT '{}',     -- JSON
  created_at INTEGER NOT NULL,
  read_at    INTEGER
);
CREATE INDEX IF NOT EXISTS notifications_user ON notifications (user_id, created_at);
CREATE INDEX IF NOT EXISTS notifications_ref ON notifications (ref);
CREATE INDEX IF NOT EXISTS notifications_from ON notifications (from_id);
-- Una sola notifica «follow» da leggere per persona (src/follows.js): chi segue mentre quella è ancora da leggere
-- aggiorna la stessa riga (data = { count, since }) invece di crearne un'altra.
CREATE UNIQUE INDEX IF NOT EXISTS notifications_follow ON notifications (user_id) WHERE kind = 'follow' AND read_at IS NULL;
-- Una sola notifica per persona e brano per le reazioni (src/reactions.js): ref è la chiave del brano.
CREATE UNIQUE INDEX IF NOT EXISTS notifications_reaction ON notifications (user_id, ref) WHERE kind = 'song_reaction';

-- Chi segue chi, a senso unico (src/follows.js). Non serve essere amici. Senza rowid: la riga e la chiave sono la
-- stessa cosa, e ogni «segui» scrive la riga più due indici (chi mi segue, chi seguo), dal più recente.
CREATE TABLE IF NOT EXISTS follows (
  follower_id TEXT NOT NULL,                 -- chi segue
  followee_id TEXT NOT NULL,                 -- chi è seguito
  created_at  INTEGER NOT NULL,
  PRIMARY KEY (follower_id, followee_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS follows_followee ON follows (followee_id, created_at DESC, follower_id);
CREATE INDEX IF NOT EXISTS follows_follower ON follows (follower_id, created_at DESC, followee_id);

-- Reazioni al brano che qualcuno sta ascoltando (src/reactions.js): una per chi reagisce, per persona e per brano.
-- Vivono 24 ore (le pulizie di ogni ora tolgono le altre; le letture guardano comunque l'età).
CREATE TABLE IF NOT EXISTS song_reactions (
  target_id  TEXT NOT NULL,                  -- a chi ascolta
  track_key  TEXT NOT NULL,                  -- la chiave del brano che stava suonando
  reactor_id TEXT NOT NULL,                  -- chi reagisce
  emoji      TEXT NOT NULL,                  -- uno degli id di src/reactions.js
  created_at INTEGER NOT NULL,
  PRIMARY KEY (target_id, track_key, reactor_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS song_reactions_reactor ON song_reactions (reactor_id);
CREATE INDEX IF NOT EXISTS song_reactions_created ON song_reactions (created_at);

-- Il registro di una playlist con collaboratori (src/playlist-activity.js): chi ha aggiunto, tolto o spostato brani,
-- chi è entrato o uscito. Più azioni uguali della stessa persona a breve distanza stanno in una riga sola. Si tengono
-- le ultime 200 per playlist; seq cresce di uno a ogni riga nuova.
CREATE TABLE IF NOT EXISTS playlist_activity (
  playlist_id TEXT NOT NULL,
  seq         INTEGER NOT NULL,
  actor_id    TEXT,                          -- null se l'account non c'è più
  kind        TEXT NOT NULL,                 -- add, remove, move, join o leave
  subject_id  TEXT,                          -- per join e leave: chi è entrato o uscito
  data        TEXT NOT NULL DEFAULT '{}',    -- JSON { count, tracks: [{ key, title, artist }] }
  created_at  INTEGER NOT NULL,
  updated_at  INTEGER NOT NULL,
  PRIMARY KEY (playlist_id, seq)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS playlist_activity_actor ON playlist_activity (actor_id) WHERE actor_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS playlist_activity_subject ON playlist_activity (subject_id) WHERE subject_id IS NOT NULL;

-- Registro delle stanze aperte: il Worker risponde 404 a un codice sconosciuto senza svegliare un Durable Object.
-- Lo stato vero (coda, tempo, persone) sta nel Durable Object; lui tiene aggiornate queste righe.
-- title, description e public sono bonus dei membri (src/jams.js): le pubbliche col titolo vanno nei consigliati
-- (GET /v1/jams). Senza CHECK apposta: nei database nati prima sono colonne aggiunte con ALTER TABLE
-- (migrations/2026-11-30-member-perks.sql), e i valori si controllano nel codice.
CREATE TABLE IF NOT EXISTS jams (
  code        TEXT PRIMARY KEY,
  host_id     TEXT NOT NULL,
  created_at  INTEGER NOT NULL,
  title       TEXT,                          -- da 1 a 40 caratteri, null se non c'è
  description TEXT NOT NULL DEFAULT '',      -- da 0 a 80 caratteri
  public      INTEGER NOT NULL DEFAULT 0     -- 1: nei consigliati, quando ha anche il titolo
);
CREATE INDEX IF NOT EXISTS jams_host ON jams (host_id);
CREATE INDEX IF NOT EXISTS jams_public ON jams (created_at) WHERE public = 1;

-- Chi è dentro a quale stanza, per toglierlo quando elimina l'account.
CREATE TABLE IF NOT EXISTS jam_members (
  code    TEXT NOT NULL,
  user_id TEXT NOT NULL,
  PRIMARY KEY (code, user_id)
);
CREATE INDEX IF NOT EXISTS jam_members_user ON jam_members (user_id);

-- Biglietti monouso per aprire il WebSocket di una stanza: valgono 30 secondi, si salva solo l'hash.
CREATE TABLE IF NOT EXISTS jam_tickets (
  hash       TEXT PRIMARY KEY,
  code       TEXT NOT NULL,
  user_id    TEXT NOT NULL,
  expires_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS jam_tickets_user ON jam_tickets (user_id);

-- Badge di ognuno. Quelli di stagione portano la stagione (YYYY-MM) e la posizione: se ne può avere uno per
-- stagione, per sempre. Gli altri hanno season vuota. Un badge non si toglie mai da solo, tranne member, che dura
-- finché dura l'abbonamento.
CREATE TABLE IF NOT EXISTS user_badges (
  user_id    TEXT NOT NULL,
  badge_id   TEXT NOT NULL,                  -- uno degli id di src/badges.js
  season     TEXT NOT NULL DEFAULT '',
  rank       INTEGER,
  tier       INTEGER,                        -- solo per member: 1, 2 o 3
  expires_at INTEGER,                        -- solo per member disdetto: vale fino alla fine del periodo pagato
  awarded_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, badge_id, season)
);
CREATE INDEX IF NOT EXISTS user_badges_season ON user_badges (season) WHERE season != '';

-- Contatori che crescono soltanto. verified_accounts: quanti account hanno confermato l'email, nell'ordine in cui
-- l'hanno fatto (i primi ricevono il badge early_supporter; chi elimina l'account non libera il posto).
CREATE TABLE IF NOT EXISTS counters (
  key   TEXT PRIMARY KEY,
  value INTEGER NOT NULL
);

-- Una riga per account con l'orologio dell'ascolto e i totali che servono a statistiche e badge.
-- Il tempo lo accredita il server: a ogni PUT /v1/me/presence, se la chiamata di prima diceva che stava suonando,
-- conta il tempo passato da allora (al massimo 90 secondi). Un orologio solo per account: più dispositivi non
-- si sommano.
CREATE TABLE IF NOT EXISTS user_stats (
  user_id          TEXT PRIMARY KEY,
  last_at          INTEGER NOT NULL DEFAULT 0,   -- istante dell'ultima chiamata
  playing          INTEGER NOT NULL DEFAULT 0,   -- cosa diceva l'ultima chiamata
  carry_ms         INTEGER NOT NULL DEFAULT 0,   -- millisecondi avanzati, non ancora un secondo intero
  credit           INTEGER NOT NULL DEFAULT 0,   -- secondi accreditati dall'ultima chiamata
  total_seconds    INTEGER NOT NULL DEFAULT 0,
  streak_days      INTEGER NOT NULL DEFAULT 0,   -- giorni di fila con almeno 10 minuti, fino a streak_day
  best_streak_days INTEGER NOT NULL DEFAULT 0,
  streak_day       TEXT,                         -- ultimo giorno (UTC) che ha contato per la serie
  rooms_hosted     INTEGER NOT NULL DEFAULT 0    -- stanze ospitate in cui sono entrate almeno 3 persone
);

-- Secondi ascoltati per giorno (UTC): per la serie di giorni, il tetto del giorno e il grafico degli ultimi 30.
CREATE TABLE IF NOT EXISTS listen_days (
  user_id TEXT NOT NULL,
  day     TEXT NOT NULL,                     -- YYYY-MM-DD, UTC
  seconds INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (user_id, day)
);

-- Secondi ascoltati per stagione (un mese di calendario, UTC). seconds è il totale vero; counted_seconds è quello
-- che vale in classifica: al massimo 12 ore per giorno, così lasciare la musica accesa tutto il giorno non vince.
-- reached_at: quando counted_seconds è arrivato dov'è (a parità, sta davanti chi c'è arrivato prima).
CREATE TABLE IF NOT EXISTS listen_seasons (
  season          TEXT NOT NULL,             -- YYYY-MM, UTC
  user_id         TEXT NOT NULL,
  seconds         INTEGER NOT NULL DEFAULT 0,
  counted_seconds INTEGER NOT NULL DEFAULT 0,
  reached_at      INTEGER NOT NULL,
  PRIMARY KEY (season, user_id)
);
CREATE INDEX IF NOT EXISTS listen_seasons_rank ON listen_seasons (season, counted_seconds DESC, reached_at, user_id);
CREATE INDEX IF NOT EXISTS listen_seasons_user ON listen_seasons (user_id);

-- Stagioni chiuse. La riga è la garanzia che una stagione si chiude una volta sola; results è la classifica
-- com'era alla chiusura (i primi 100): JSON [{ rank, user_id, seconds }].
CREATE TABLE IF NOT EXISTS seasons (
  id        TEXT PRIMARY KEY,                -- YYYY-MM
  closed_at INTEGER NOT NULL,
  results   TEXT NOT NULL DEFAULT '[]'
);

-- Visite ai profili: una per visitatore, per profilo, al giorno (UTC). La chiave è un hash di giorno, profilo e
-- visitatore: nel database non resta scritto chi ha guardato chi. Le righe dei giorni passati si cancellano.
CREATE TABLE IF NOT EXISTS profile_views (
  key     TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,                     -- il profilo visitato
  day     TEXT NOT NULL                      -- YYYY-MM-DD, UTC
);
CREATE INDEX IF NOT EXISTS profile_views_user ON profile_views (user_id, day);
CREATE INDEX IF NOT EXISTS profile_views_day ON profile_views (day);

-- Sostegni (donazioni e abbonamenti) arrivati dal webhook per un'email che non ha ancora un account: si applicano
-- quando un account conferma quell'email. Dell'email resta solo lo SHA-256; del pagamento solo il tipo e il livello.
CREATE TABLE IF NOT EXISTS pending_supports (
  email_hash TEXT NOT NULL,
  kind       TEXT NOT NULL CHECK (kind IN ('supporter', 'member')),
  tier       INTEGER,                        -- solo per member
  expires    INTEGER,                        -- solo per member disdetto: fino a quando vale
  created_at INTEGER NOT NULL,
  PRIMARY KEY (email_hash, kind)
);

-- L'istante dell'ultimo evento di abbonamento applicato per ogni email (hash): una consegna ripetuta o arrivata in
-- ritardo, più vecchia di questa, non riporta indietro lo stato.
CREATE TABLE IF NOT EXISTS support_events (
  email_hash TEXT NOT NULL,
  kind       TEXT NOT NULL,
  event_at   INTEGER NOT NULL,
  PRIMARY KEY (email_hash, kind)
);

-- Biglietti monouso del giro dal browser (Discord): valgono 60 secondi e li usa solo chi conosce il segreto di
-- cui `challenge` è lo SHA-256. Si salva solo l'hash del biglietto. kind 'signin': si scambia con una sessione
-- dell'account user_id. kind 'link': collega a user_id il Discord letto al ritorno (discord_id, discord_username),
-- e lo può usare solo una sessione di quello stesso account.
CREATE TABLE IF NOT EXISTS auth_tickets (
  hash             TEXT PRIMARY KEY,
  kind             TEXT NOT NULL DEFAULT 'signin' CHECK (kind IN ('signin', 'link')),
  user_id          TEXT NOT NULL,
  challenge        TEXT NOT NULL,
  device           TEXT,
  discord_id       TEXT,
  discord_username TEXT,
  google_sub       TEXT,                     -- kind 'link' per Google: l'account Google letto al ritorno
  expires_at       INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS auth_tickets_user ON auth_tickets (user_id);

-- Anteprime dei link del profilo (src/links.js): quello che l'oEmbed di YouTube, Spotify o SoundCloud ha risposto,
-- una riga per indirizzo canonico (key = prime 32 cifre dello SHA-256). Valgono un giorno (status 'ok' e 'gone'),
-- un'ora se l'ultimo tentativo è fallito ('error'); le righe di una settimana fa si cancellano ogni ora.
-- Niente di una persona: la stessa riga serve a tutti quelli che mettono quel link.
CREATE TABLE IF NOT EXISTS link_previews (
  key        TEXT PRIMARY KEY,
  provider   TEXT NOT NULL,                  -- youtube, spotify o soundcloud
  url        TEXT NOT NULL,                  -- l'indirizzo canonico chiesto all'oEmbed
  status     TEXT NOT NULL CHECK (status IN ('ok', 'gone', 'error')),
  title      TEXT,
  author     TEXT,
  thumbnail  TEXT,                           -- https, da un host fisso del sito
  fetched_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS link_previews_fetched ON link_previews (fetched_at);

-- «Year in music» condiviso (src/recaps.js): una scheda per account, solo i numeri che la persona ha scelto di
-- mostrare, mai la lista degli ascolti. visibility: friends (solo amici) o everyone (anche una pagina pubblica).
-- image: l'immagine della scheda per l'anteprima del link, JSON { key, type } come avatar, solo con everyone.
CREATE TABLE IF NOT EXISTS recaps (
  user_id    TEXT PRIMARY KEY,
  data       TEXT NOT NULL,
  visibility TEXT NOT NULL,
  image      TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

-- Brani in evidenza (src/featured.js): canzoni caricate su Wavo che le app mettono in cima a «Popular right now».
-- Si aggiungono con scripts/brano-in-evidenza.mjs, mai dalle app. Audio e copertina sono oggetti R2 (chiavi come
-- quelle delle immagini); la copertina si legge da /v1/media, l'audio da /v1/tracks/<id>/audio.
-- rank: il posto nella fila (1 il primo); NULL = non più in evidenza ma ancora ascoltabile.
CREATE TABLE IF NOT EXISTS featured_tracks (
  id          TEXT PRIMARY KEY,               -- 16 caratteri [a-z2-7]; la key del brano è wv:<id>
  title       TEXT NOT NULL,
  artists     TEXT NOT NULL,                  -- JSON [{ "name": "…" }]
  album       TEXT,
  duration_ms INTEGER NOT NULL,
  explicit    INTEGER NOT NULL DEFAULT 0,
  audio_key   TEXT NOT NULL,
  audio_type  TEXT NOT NULL,                  -- audio/mp4 o audio/mpeg
  cover_key   TEXT,
  rank        INTEGER,
  created_at  INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS featured_tracks_rank ON featured_tracks (rank);
