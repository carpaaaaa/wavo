# Mac app and the real server: working notes

Running log of wiring the Mac app to the server through PlayerCloud. Newest state first in "State", log below.

## State (2026-11-27)
- Read: docs/API.md, PlayerCloud public API, app services (Servizi.swift and the demo ones), views that call them.
- Nothing wired yet.

## Plan
- `Stato/Server.swift`: one `APIClient` (base URL from `@AppStorage("server")`, env `SERVER` overrides), Keychain session
  store, launch check (health + restore), session events, presence reporter, URL callbacks, library sync.
- `Stato/Portachiavi.swift`: `SessionStore` on a Keychain generic password (service = bundle id).
- `Stato/ServiziServer.swift` (account + mapping helpers), `ServiziServerSociale.swift`, `ServiziServerLibreria.swift`.
- `Stato/ProvaServer.swift`: headless proof (`SCATTO_SERVER=1`), facts JSON next to the PNG.
- AppModel: only `servizi` selection (account, sociale, libreria; catalogo and impostazioni stay as AppModel sets them)
  and `raccontaAlServer`.
- Avvio: `onOpenURL`, demo/real switch for captures, hook for the proof.

## Log
- Session start. Coordinator note: `AppModel.init` now sets `servizi.impostazioni = ImpostazioniVere(...)`; when
  switching demo/real replace only account, sociale, libreria.
