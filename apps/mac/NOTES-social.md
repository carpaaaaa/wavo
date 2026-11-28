# Followers, song reactions and playlist activity: working notes

The social graph on top of friends. Contract in `docs/API.md` (sections Followers, Song reactions, Activity of a
playlist with collaborators). Server files: `server/src/follows.js`, `reactions.js`, `playlist-activity.js`; migration
`server/migrations/2026-11-28-social-graph.sql` (the same tables and columns are in `schema.sql`).

## App layer

One new service, `ServizioRete` (`Stato/ServiziRete.swift`), with a demo version (`ServiziProvaRete.swift`, `ProvaRete`)
and a server version (`ServiziServerRete.swift`, `ServerRete`). `Servizi.rete` defaults to the demo one; `Server.collega`
puts the real one in, `usaDatiDiProva` puts the demo one back.

No request of its own, no timer. Everything it shows comes from reads the app already does:
- the profile numbers and "do I follow them" from `GET /v1/users/:handle` (`ServerSociale.altro` calls `rete.ricorda`),
  mine from `GET /v1/me` (`ricorda(me:)`);
- my reaction to what a friend plays from `GET /v1/friends/activity` (`my_reaction`, `can_react`);
- the news (follows, reactions) and the reactions received on my current song from the pulse (`Server.controlloPeriodico`
  calls `rete.leggi(pulse)`).

`ServerRete.disponibile` is false until the server proves it knows these features (a `follow` field on a profile, a
`reactions` key in the pulse). With an older server every new view hides itself, nothing errors.

Views (all new files): `Design/Reazioni.swift` (flat signs, the picker, the button on a friend row, the chips in the
player bar), `Viste/VistaRete.swift` (counts on the profile card, Follow button, followers and following sheet, the
two cards on the Friends page, the unread count on the Friends icon), `Viste/RegistroPlaylist.swift` (the Activity tab).

Hooks in shared files, one or two lines each: `Servizi.swift` (`rete`), `Server.swift` (create, connect, forget, pulse),
`ServiziServerSociale.swift` (three `ricorda` calls), `VistaProfilo.swift` (`RigaSeguaci`, reaction button on the
now playing row), `VistaPersona.swift` (`PulsanteSegui`), `VistaAmici.swift` (reaction button on the row, `TesseraRete`),
`LettoreBarra.swift` (chips), `VistaRaccolta.swift` (tab switch), `Finestra.swift` (badge), `Avvio.swift`
(`foglio:seguaci`, `foglio:seguiti` captures).

## Captures and proof

Demo world, off screen: `SCATTO_VISTA=amici` (reaction buttons, Followers card, Updates, Who can),
`persona:giuli` (Follow and Following, counts), `profilo`, `foglio:seguaci`, `foglio:seguiti`, `playlist:buonumore`
with `PROVA_REGISTRO=1` (Activity tab). `PROVA_SELETTORE=<handle>` keeps that person's reaction picker open;
`PROVA_SENZA_REAZIONI=1` hides the chips; `PROVA_TUTTE_REAZIONI=1` lets the one demo friend who turned reactions off react.

Against a real local server: the existing proof (`SCATTO_SERVER=1 SERVER=http://127.0.0.1:<port>`) has a new step,
`social_graph` (follow both ways, profile numbers, followers list, news from the pulse, reaction and the tally on the
other side, removing it, the activity log, marking news read). PlayerCloud has `LiveSocialGraphTests`
(`LIVE_SERVER=1 LIVE_SERVER_URL=http://127.0.0.1:<port>`).

## Decisions

- Followers see what the public profile shows. Listening activity stays with friends. The only thing a follower can do
  with a song is react, and only when the person sets `song_reactions: followers`; the Mac app shows the reaction picker
  only where it already shows what someone plays, which is for friends, so that option is reachable from other clients
  (or later, if a profile shows now playing to followers).
- Reaction signs are ids; the Mac app draws them as flat SF Symbols in one colour each (heart, flame, bolt, clap,
  headphones, repeat, drop). No face emoji: the system ones are shaded spheres.
- Costs (D1 rows written): follow = row + 2 counters + 1 notification upsert; repeat follow = 0; unfollow = same as follow;
  new reaction = row + notification upsert; changing or removing = row + notification; activity = 1 row per entry,
  merged entries 1 update, and 0 for playlists without collaborators; reads add one query to the pulse (the tally).
- Limits: 1,000 followed accounts, 200 new follows a day, 30 social writes a minute (`RL_SOCIAL`), 250 reactors per
  song, 24 hour reactions, 200 activity entries per playlist, entries merge within 10 minutes.

## Windows port notes

- Routes: `PUT` and `DELETE /v1/users/:handle/follow`; `GET /v1/users/:handle/followers` and `/following` (paged, items are
  a compact user plus `since` and `following`); `DELETE /v1/me/followers/:user_id`; `PUT` and `DELETE
  /v1/users/:handle/reactions/:track_key` (key URL-encoded, body `{ emoji }`); `GET /v1/playlists/:id/activity` (paged).
- Changed shapes, all additive: public profile `followers`, `following`, `follow { following, follows_you, can_follow }`;
  `GET /v1/me` `counts.followers`, `counts.following`; `privacy.follow_policy`, `show_follow_counts`, `song_reactions`;
  friends activity entries `my_reaction`, `can_react`; pulse `reactions { track_key, counts, total }`; notification kinds
  `follow { count, since }` and `song_reaction { track_key, title, artist, count, emojis }`.
- Models to add: `FollowPolicy`, `FollowState`, `FollowEntry`, `SongReaction` (7 ids), `ReactionPolicy`,
  `ReceivedReactions`, `PlaylistActivity` (+ kind and `ActivityTrack`); decode everything new with a default so an older
  server still works, and use the pulse `reactions` key (and the profile `follow` field) to know the server supports it.
- Views: counts row and Follow button on the profile, the followers and following sheet, the reaction picker (seven
  flat glyphs, Segoe UI Emoji can stand in for the ids listed in `docs/API.md`), reaction chips, the Followers and
  privacy cards, the Activity tab on collaborative playlists, the unread count on Friends.
- Cache rules to copy: counts and follow state come from the last profile read, the reaction state from the last friends
  activity read, the news from the last pulse. No new requests.
