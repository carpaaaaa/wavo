# Bonus dei membri e ritocchi al profilo: note per il client Windows

Scelte di carpa del 30 novembre 2026, sulla tavola `design/tavola-membri/` (`index.html`, `tavola.css`, scatto
`tavola-2026-11-30.png`). Lo stesso giorno il tema Dither è stato sostituito dal Neon «Insegna», tavola
`design/tavola-neon/` (`tavola.html`, scatto `tavola-2026-11-30.png`): vedi A1, A2 e A2b. Contratto del server in
`docs/API.md` (sezioni «Member perks» e «Public rooms», scritte dalla sessione del server). Qui: cosa fa l'app Mac,
dove sta, misure e colori, così che `apps/windows` faccia lo stesso.

## Il diritto (chi ha i bonus)

Due regole, dalla seconda scelta di carpa del 30 novembre 2026 («le stanze pubbliche le ha anche chi dona, non solo chi
paga 5 al mese; chi paga 5 al mese ha la personalizzazione del profilo»):

- **Personalizzazione del profilo** (bordo, temi dell'anello, immagine dietro la scheda): chi ha il badge `member`
  (qualsiasi livello, finché la membership dura) o i badge `founder` e `founder_friend` (nelle app «GOAT», dall'11
  dicembre 2026). Gli altri badge (`supporter`, `contributor`, ...) no. È `Profilo.membro`.
- **Stanze pubbliche** (titolo, riga, «Show in Rooms for you»): qualsiasi sostegno, cioè `supporter` (una donazione
  qualsiasi, per sempre), `member`, `founder`, `founder_friend` o `contributor`. Chi è membro le ha sempre. È `Profilo.stanzePubbliche`.
- Il mio diritto: `perks: { member, rooms }` di `GET /v1/me` e di `PATCH /v1/me`. Sta ACCANTO a `user`, non dentro. Se
  manca tutto `perks` (server di prima, che non conosce i bonus) il mio profilo vale come NON membro e senza stanze per
  tutto quello che scrive sul server: foglio coi lucchetti, pannello della jam senza titolo, anche con i badge giusti.
  Se manca solo `rooms` (server di prima del 30 novembre, quando le stanze erano dei membri) vale `member`
  (`Perks.init(from:)`). Codice: `ServerSociale.sonoMembro` e `mio()` in `Stato/ServiziServerSociale.swift`; `Perks`,
  `Me.isMember` e `Me.canListRooms` (che invece ripiegano sui badge, solo per leggere) in
  `Packages/PlayerCloud/Sources/PlayerCloud/Models/User.swift`.
- Il diritto degli altri: dai loro badge (`UserProfile.hasMemberPerks`, `Perks.fromBadges`, `Profilo.membro` e
  `Profilo.stanzePubbliche` nell'app).
- Il server toglie già i bonus a chi non ha più il diritto: `plate`, `background`, `card` arrivano `null` e gli anelli
  `gold`/`shadow`/`neon` arrivano `solid` col colore di prima. L'app disegna quello che arriva; in più non mostra i
  temi se `membro` è falso (`Profilo.bordoVisibile`, `temaAnelloVisibile`, `schedaIntera`).
- Scegliere un bonus senza diritto: 403 `{ "error": "members_only" }` (tutto il `PATCH` rifiutato). Testo per chi usa
  l'app: «That's for members. Support Wavo on Buy Me a Coffee to unlock it.» (`TestiMembri.soloMembri`). Una stanza col
  titolo o pubblica senza nessun sostegno: 403 `supporters_only`, testo «Public rooms come with any support, even a
  single coffee. Support Wavo on Buy Me a Coffee to unlock them.» (`TestiMembri.soloSostenitori`). Toglierli si
  può sempre (`plate: null`, anello semplice, `DELETE /v1/me/background`, titolo vuoto, `public: false`).
- Dove si diventa membri: https://buymeacoffee.com/charstudio (`TestiMembri.pagina`). Nel foglio del profilo i temi
  chiusi hanno il lucchetto e il cartellino «Members» (oro F2CF74 sullo scuro, 8A5E08 sul chiaro, fondo E6B646 al 16%);
  toccandoli si apre quella pagina. Per chi ha il diritto niente lucchetti, e sotto «Unlocked: you're a founder.» o
  «Unlocked with your membership. Thank you.».
- Salvataggio (`ServerSociale.salva`): `plate`, `card` e `avatar_ring` partono SOLO se chi usa l'app li ha cambiati
  rispetto a quello che il foglio ha mostrato all'apertura. È importante: a chi non ha il diritto il server manda
  `card: null` e gli anelli dei temi come `solid`; rimandarli così a ogni salvataggio cancellerebbe sul server il tema e
  il velo salvati, e al ritorno del diritto non tornerebbe niente. Un velo mai scelto (`card` nullo) nel foglio parte da
  0,9 (`SfondoIntero.veloDiBase`) e non parte finché non si tocca il cursore. Un anello coi temi cambiato da chi non ha
  più il diritto parte come `solid` (se no il server rifiuterebbe tutto il salvataggio).
- Il salvataggio non è un passo solo: prima `PATCH /v1/me` (tutto o niente), poi le immagini una alla volta. Se
  un'immagine non passa, quello che è già arrivato resta salvato: il foglio lo prende come nuovo punto di partenza
  (`PassoSalvataggio`, `avanza` in `Viste/FoglioModificaProfilo.swift`), la pagina del profilo si rilegge, e un nuovo
  «Save» rimanda solo quello che manca (un'immagine già caricata non si ricarica).

## Quando il diritto cambia, senza riavviare

Il server dà il badge `member` dal webhook di Buy Me a Coffee (`POST /v1/hooks/bmc`, `server/src/support.js`) e crea una
notifica `badge` con `data.badge_id = "member"` (la `ref` sul server è `member`, ma nel JSON delle notifiche non c'è:
si guarda `data.badge_id`). L'app se ne accorge da sola, in tre modi, tutti in `Stato/Server.swift`:

- **Ritorno all'app**: a ogni `didBecomeActive` si rilegge il diritto, al massimo una volta ogni 30 secondi (accanto al
  controllo periodico, che resta a una volta al minuto).
- **Dopo «Become a member»**: tutti i posti che aprono la pagina di Buy Me a Coffee passano da un punto solo
  (`AppModel.apriPaginaMembri`: il pulsante e i bonus chiusi del foglio del profilo, le due righe del pannello della
  jam), che fa partire `Server.aspettaMembro`. Per 10 minuti dal tocco, finché il diritto non arriva, si rilegge ogni
  10 secondi, ma SOLO con l'app davanti: chi tocca il pulsante finisce nel browser, l'app va dietro e il giro si ferma
  (`didResignActive` lo cancella, nessun timer in sottofondo). Al ritorno (`didBecomeActive`) si rilegge subito, senza
  il limite dei 30 secondi, e il giro riparte. Finisce quando `perks.member` è vero, dopo 10 minuti o all'uscita. Dalle
  righe delle stanze del pannello della jam (`apriPaginaMembri(stanze: true)`) finisce anche quando arriva solo
  `perks.rooms`: lì basta un caffè.
- **Notifica**: nel controllo periodico (`GET /v1/me/pulse`, `leggiInviti`) una notifica `badge` non letta e non ancora
  vista con `badge_id` `member` fa rileggere subito, se il profilo mostrato non è già membro; con `badge_id`
  `supporter` (un caffè) se il profilo mostrato non ha ancora le stanze pubbliche.

La lettura (`Server.rileggiDiritto`) costa poco: UNA richiesta, `GET /v1/me` (`ServerSociale.diritto`, che torna
`Diritto { membro, stanze }`), che non tocca niente. Solo se `perks.member` o `perks.rooms` sono diversi da `membro` e
`stanzePubbliche` del profilo che l'app mostra si rilegge il profilo intero (`mio()`:
`/v1/me`, numeri e playlist) e lo si mette in `app.profilo`. Letture che arrivano insieme (ritorno, attesa, notifica)
diventano una. Una lettura andata male (rete giù, server che non risponde) non cambia niente. Niente blocca la finestra:
tutto è asincrono. Se nel frattempo si è usciti o è entrato un altro account, quello che torna si butta.

La pagina del profilo segue `app.profilo` da sola. Il foglio del profilo aperto (`prendiDiritto` in
`Viste/FoglioModificaProfilo.swift`) guarda `app.profilo?.membro`: quando cambia, lucchetti e cartellini «Members»
spariscono (o tornano), e sotto i bonus compare da sola «Unlocked with your membership. Thank you.». Il foglio NON si
ricarica (si perderebbe quello che si sta scrivendo): i campi che il server manda solo a chi ha il diritto (`bordo`,
`anello`, `sfondo`, velo, sfocatura) e i badge prendono il valore nuovo nell'originale, e nella bozza solo dove non sono
stati toccati. Così un «Save» subito dopo non cancella sul server il bordo, l'anello o l'immagine che il server ha appena
rimandato (vedi il salvataggio qui sotto). Windows: stessa cosa, stessi tempi (30 secondi, 10 secondi per 10 minuti,
mai col programma dietro).

Prova senza finestre: `PROVA_DIVENTA_MEMBRO=<secondi>` (solo DEBUG, dati di prova) fa diventare membro il mio profilo
dopo quei secondi, col bordo e l'anello Gold «tornati dal server»; con `PROVA_SENZA_BADGE=1` si parte da non membro
(`SCATTO_VISTA=foglio:modificaProfilo PROVA_SCHEDA=aspetto PROVA_SCORRI=membri`, oppure `SCATTO_VISTA=profilo`).

## A1. Bordo della scheda (`plate`)

Campo `plate: { "style": "gold" | "shadow" | "neon" }` o `null`. Codice: `Design/TemiMembri.swift` (`BordoScheda`,
`BordoSchedaSopra`) e `Design/Insegna.swift` (`BordoInsegna`), messo in `SchedaProfilo` (`Viste/VistaProfilo.swift`)
fuori dal ritaglio della scheda: Gold e Shadow dietro, Neon sopra. Scheda: raggio 22 punti. Il bordo sta tutto fuori
dalla scheda (del Neon entrano solo il bagliore e il riflesso).

**Il nome `dither`.** Neon ha preso il posto di Dither il 30 novembre 2026: l'id è `neon`. Il server accetta ancora
`dither` in scrittura (dai client installati prima) e lo salva come `neon`; non lo manda più: quello salvato prima
esce come `neon` (`server/migrations/2026-11-30-neon.sql` riscrive il database). L'app Mac legge `dither` come `neon`
in ogni caso (`PlateStyle.currentName` in `Packages/PlayerCloud/.../Models/User.swift`, `TemaMembro(id:)`).
Windows: stessa cosa, `dither` letto come `neon`, e si scrive solo `neon`. Un client che non conosce `neon` lo prende
come uno stile sconosciuto: niente bordo, anello semplice.

- **Gold**: filo di 3 punti fuori dalla scheda (raggio 25), sfumatura conica d'oro che fa un giro in 9 secondi, più un
  filo di 1 punto appena dentro la scheda, FFECB4 al 22%. Fermate (dall'alto, in senso orario): 8A6418 0%, E9C66A 12%,
  FFF3C4 18%, E9C66A 24%, A9801F 40%, F2CF74 60%, 8A6418 75%, D9B24E 88%, 8A6418 100%.
- **Shadow**: aura nera e viola fino a circa 26 punti fuori (la scheda allargata di 6 punti, sfumata di 20), opacità
  0,95, giro in 8 secondi; fermate 000000 0%, 6D28D9 18%, 0B0414 34%, A855F7 52%, 000000 68%, 4C1D95 84%, 000000.
  Più un filo di 2 punti che gira al contrario in 8 secondi: 0B0414, 8B5CF6 25%, 0B0414 50%, 6D28D9 75%, 0B0414.
  La pagina del profilo lascia 26 punti in cima (invece di 14) quando il bordo è Shadow.
- **Neon («Insegna»)**: un tubo rosso a pezzi, come un'insegna, SOPRA la scheda (come sulla tavola, z-index 5).
  - Tubo largo 2,6 punti, con il centro a 3 punti fuori dalla scheda: rettangolo allargato di 3 per parte, angoli ad
    arco di cerchio di raggio 25 con lo stesso centro degli angoli della scheda.
  - I pezzi, dall'alto al centro in senso orario: metà destra in alto (lunga w/2 - 22), angolo in alto a destra (un
    quarto di cerchio), lato destro in tre terzi uguali (il lato è h - 44), angolo in basso a destra, metà destra in
    basso, metà sinistra in basso, angolo in basso a sinistra, lato sinistro in tre terzi, angolo in alto a sinistra,
    metà sinistra in alto. Ogni pezzo perde 4,3 punti per capo: fra due pezzi 8,6 punti (6 + la larghezza del tubo),
    capi tondi, quindi si vedono 6 punti d'aria. Un pezzo più corto di zero non c'è.
  - Sotto, i pezzi spenti: 5A1421 pieno. Sopra, i pezzi accesi: tubo FF2D4A e anima FFD9DE larga il 36% (capi
    tondi), con un bagliore a catena (`filter: drop-shadow(...)` del CSS: ogni ombra è fatta da tutto quello che c'è
    prima): sfocatura 1,2 FF2D4A al 95%, 6 F71735 al 60%, 18 F71735 al 24% (raggi di sfocatura del CSS, in punti).
  - Il ritmo: ogni pezzo acceso cambia solo opacità. Giro di 7 secondi: 0% opacità 0,12, 5% 1, tiene fino al 66%,
    74% di nuovo 0,12, fino al 100% 0,12 (i due cambi con l'ease-in-out del CSS, cubic-bezier(0,42, 0, 0,58, 1)). Ogni
    pezzo ha un ritardo, e prima del ritardo vale 0,12: metà in alto passo 0, angoli in alto 1, terzi dei lati 2, 3, 4
    dall'alto, angoli in basso 5, metà in basso 6; ritardo = passo × 0,2 secondi. Quindi si accende dall'alto verso il
    basso, a specchio sui due lati, tiene, e si spegne nello stesso verso fino alla brace (mai nero: il tubo spento più
    il 12% di quello acceso).
  - Dentro la scheda, fermo, il riflesso: un filo di 1 punto FF6074 al 14% sul bordo e fasce F71735 concentriche
    (raggio interno = 22 meno la distanza): da 0 a 2 punti al 7,5%, da 2 a 4 al 5%, da 4 a 7 al 3,2%, da 7 a 11 all'1,6%.
  - La pagina del profilo lascia 26 punti in cima (invece di 14) anche col Neon, per il bagliore.

## A2. Anello della foto coi temi

`avatar_ring.style` accetta anche `gold`, `shadow`, `neon` (e `dither`, che diventa `neon`, vedi A1), scelto a parte
dal bordo (bordo Gold con anello Shadow va bene). Il colore resta salvato ma non si vede; la decorazione resta e si
disegna sopra nei colori del tema (A2b). Codice: `AnelloTema` in `TemiMembri.swift` (Neon: `AnelloInsegna` in
`Insegna.swift`), dietro la foto in `FotoProfilo` (`Design/EffettiProfilo.swift`). Foto di 88 punti; fra foto e tema
c'è sempre il bordo di 4 punti nel colore della scheda.

- **Gold**: fascia d'oro da 4 a 7 punti fuori dalla foto, stesse fermate del bordo, giro in 6 secondi.
- **Shadow**: aura da 4,5 punti fuori che sfuma (opacità 0,95 × e^-(x/6,5)²) fino a circa 16 punti, colori 000000,
  7C3AED, 0B0414, A855F7, 000000, giro in 5 secondi; più un filo da 4 a 5,5 punti, 0B0414, A78BFA, 0B0414, 7C3AED,
  0B0414, che gira al contrario.
- **Neon**: tubo largo 2,6 con il centro a 5,5 punti fuori dalla foto (la fascia da 4 a 7 degli altri temi), otto
  pezzi da un ottavo di giro a partire dall'alto, con 7,9 punti d'aria lungo il cerchio fra uno e l'altro (6 × 0,88 più
  la larghezza; capi tondi). Colori, spento e acceso come il bordo; il bagliore è quello del bordo × 0,88 (la tavola
  disegna la foto a 100, l'app a 88): 1,06, 5,3, 15,8. Passi dall'alto in senso orario 0, 1, 2, 3, 3, 2, 1, 0 (a
  coppie, a specchio), ritardo = passo × 0,4 secondi, stesso giro di 7 secondi del bordo.

## A2b. La decorazione nei colori del tema dell'anello

Tavola `design/tavola-neon/`, sezione 2. Codice: `DecorazioneTema` in `Design/DecorazioniFoto.swift`, scelta da
`DecorazioneFoto` quando l'anello ha un tema che si vede (`Profilo.temaAnelloVisibile`, passato da `FotoProfilo`).
Senza tema la decorazione resta com'era: il colore dell'anello e il passaggio di luce (provato pixel per pixel contro
la versione di prima). Con un tema il passaggio di luce non c'è: si muove col tema.

La figura è la stessa di sempre, pezzo per pezzo (`DisegnoDecorazione.pezzi`): ogni pezzo sa se è pieno, se è una linea
(e quanto spessa), la sua opacità, se è un taglio chiaro (la fascia della corona, la faccia dei rombi: bianchi sopra) e
se è piccolo (foglie dell'alloro, palline della corona, perline, puntini dei rombi). Le misure della tavola sono per una
foto di 100: un «pixel della tavola» è lato/100 punti. Per tutti i temi niente della figura entra nella foto: si toglie
un disco di raggio (lato/2 + 3,5) punti (la figura sta sopra la foto, il bagliore si ferma sul bordo di 4 punti). La
tela della figura è più larga di quella senza tema: lato + 2 × 53 × lato/88.

- **Gold**: il corpo della figura (senza i tagli, con le opacità dei pezzi) fa da maschera ferma alla stessa sfumatura
  conica d'oro dell'anello (stesse fermate), che gira in 6 secondi in senso orario, come l'anello; i tagli chiari
  bianchi sopra, con la loro opacità.
- **Shadow**: sotto, fermo, un contorno nero di 1 pixel della tavola nei quattro versi, un alone nero (sfocatura 4) e
  uno viola 6D28D9 all'85% (sfocatura 8), a catena come il bagliore del Neon; sopra, il corpo della figura fa da
  maschera a una sfumatura conica 3B1785, C4B5FD 25%, 3B1785 50%, 8B5CF6 75%, 3B1785 che gira in 5 secondi al
  contrario, come il filo dell'anello; i tagli bianchi sopra.
- **Neon**: la figura diventa una linea accesa. Le linee restano linee con il loro spessore, le forme piene diventano
  il loro contorno: 1,5 pixel della tavola, 1,2 le piccole; i tagli chiari un filo FFD9DE (0,9 pixel se pieni, se no
  l'80% della linea) al 95%. Sotto, ferma, la figura spenta in 5A1421 (tagli al 70%); sopra la figura accesa FF2D4A con
  l'anima FFD9DE larga il 38% (non sulle piccole) e il bagliore del bordo × lato/100. L'accesa segue il ritmo
  dell'insegna con ritardo 1,4 secondi: si accende per ultima, dopo l'anello.

## Prestazioni (le regole di questo Mac, da tenere anche su Windows)

- Nessuna sfumatura conica o radiale ridisegnata a ogni fotogramma: i colori stanno in immagini disegnate una volta
  (`TelaTemi`: ruote di 384 pixel, anelli alla misura della foto) che ruotano con una trasformazione.
- Attorno alla foto (cerchio) anello, sfumatura e aura sono già dentro l'immagine: niente maschere. Solo il bordo della
  scheda gira dentro una maschera ferma ad anello, grande quanto la scheda.
- Nessuna sfocatura sopra qualcosa che gira: l'alone di Shadow è un'immagine sfumata fatta una volta per misura.
- Il Neon: ogni pezzo acceso è un'immagine fatta una volta col suo bagliore dentro; a ogni fotogramma cambia solo
  l'opacità delle immagini. Il bordo della scheda usa due immagini sole (un pezzo dritto, stirato fra i due capi, e un
  angolo girato a specchio): scrivere la bio non crea immagini nuove. L'anello: un'immagine per passo più quella dei
  pezzi spenti. La figura: spenta e accesa. Le figure Gold e Shadow: una maschera ferma (e l'alone di Shadow) sopra una
  ruota che gira.
- L'orologio del Neon è uno solo per bordo, anello e figura (tempo assoluto modulo 7 secondi), così stanno al passo
  anche se compaiono in momenti diversi. I fotogrammi si chiedono solo mentre un pezzo cambia (circa metà del giro
  per anello e bordo, meno di un secondo per la figura); nelle tenute niente (`OrarioInsegna`). Fermo vuol dire tutto
  acceso. Quando riparte (finestra di nuovo attiva, movimento ridotto spento) il giro riprende da 1,8 secondi, dentro
  la tenuta accesa, se no la scheda passerebbe di colpo dal tutto acceso alla brace.
- Fuori dallo schermo (la scheda scorsa via) anche il Neon si ferma (`onScrollVisibilityChange`).
- Tutto fermo con «Reduce motion» del sistema o «Reduce profile effects» dell'app, e quando la finestra non è attiva
  (`scenePhase` diverso da `active`: coperta, ridotta, app dietro).
- Le immagini si fanno sul thread principale solo la prima volta: le tre ruote all'avvio in un lavoro di sfondo
  (`TelaTemi.preparaRuote`); l'alone di Shadow per un'altezza arrotondata in su a passi di 32 punti (scrivere la bio
  non crea un'immagine nuova a ogni riga), poi stirato all'altezza vera solo nel pezzo di mezzo, fra i due angoli
  (`resizable(capInsets:)`, `TelaTemi.bordoAlone`); le cache degli anelli e degli aloni tengono al massimo 12 immagini.

## A3. Immagine dietro tutta la scheda (`background` + `card`)

- «Whole card» vuol dire: c'è `background` e chi ha il profilo è membro. Il banner allora non si disegna (resta il suo
  posto alto 118 punti, più la nota), l'immagine copre tutta la scheda (non la pagina) e la scheda è sempre scura.
- Velo (colore 0C0A10, dall'alto in basso): 0,45 × opacità in alto, 0,8 × al 12% dell'altezza, 0,9 × al 30%, 0,95 × in
  fondo, con opacità = `card.opacity` (da 0,2 a 1; di partenza 0,9): le schede sono alte e il nome sta nel primo quinto.
  Sfocatura: `card.blur` (da 0 a 40) diventa una sfocatura
  gaussiana di metà di quei punti, fatta UNA VOLTA quando l'immagine si decodifica (`SequenzaImmagine` in
  `Design/ImmagineAnimata.swift`), anche per ogni fotogramma delle GIF: niente filtri sullo schermo. Un'animazione
  sfocata che non sta nei 40 MB di fotogrammi in memoria resta sul primo fotogramma (se no si sfocherebbe mentre
  suona). Il cursore «Blur» rilegge l'immagine solo quando si ferma (un quarto di secondo).
- Il bordo fra la foto e l'immagine è 0C0A10 al 90%.
- Caricamento: `PUT /v1/me/background` (8 MB, membri; oltre 8 MB 413 prima del controllo del diritto). «Banner only»
  lo toglie con `DELETE`.

## A4. Foglio del profilo (`Viste/FoglioModificaProfilo.swift`, scheda «Look»)

Righe come sulla tavola, scelte a pillola alte 30 punti (`ChipScelta`, filo d'inchiostro di 1,5 quando scelta,
lucchetto quando chiusa):
- «Plate border»: None, Gold, Shadow, Neon (col tondo di 14 punti del tema; quello del Neon è un tondo 1A0A0E con
  quattro pezzi di tubo FF2D4A larghi 1,6 e l'anima FFD9DE di 0,6, a 3 punti dal bordo, e un filo di bagliore).
- «Photo ring»: None, Line, Double col loro colore; sotto Gold, Shadow, Neon.
- «Background»: Banner only, Whole card; con Whole card la scelta dell'immagine (passa dal ritaglio, F) e i cursori
  «Veil» (20-100%) e «Blur» (0-40).
- Cursori piatti senza vetro (`CursorePiatto`). La scheda «Status» ora si chiama «Note».

## A5. Stanze pubbliche: «Rooms for you» e la pagina Rooms

- `POST /v1/jams` con `title` (1-40), `description` (0-80), `public`; si mandano solo se c'è qualcosa (una stanza
  senza niente si apre come prima). `PATCH /v1/jams/:code` per cambiarli (solo l'ospite, 403 `not_host`; risponde come
  `GET`). `title` è `null` se manca, `description` sempre testo, una stanza pubblica ha sempre un titolo. Scegliere un
  titolo, una riga o la stanza pubblica viene con qualsiasi sostegno (`perks.rooms`, vedi «Il diritto»); senza, 403
  `supporters_only`.
- Il WebSocket non porta il titolo: l'app lo legge con `GET /v1/jams/:code` dopo essere entrata (`JamVera.leggiAnnuncio`)
  e lo rimette in ogni stato.
- Pannello della jam (`Viste/PannelloJam.swift`): per chi ha le stanze pubbliche (`Profilo.stanzePubbliche`, anche solo
  un caffè), prima di aprire, «Title», «A line about it» e «Show in Rooms for you» (sotto «Anyone can join. People into
  similar music see it first»; spento e grigio finché il titolo è vuoto), tasto «Start room»; dentro la stanza il titolo
  sopra il codice, la riga, «Shown in Rooms for you» e una matita per cambiarli. Per chi non ha mai sostenuto il
  progetto «Start a jam» e la riga «Name your room and show it in Rooms for you. Any support unlocks it, even a single
  coffee.» col cartellino «Supporters» (lo stesso oro del cartellino «Members», `CartellinoMembri(testo:)`) che apre
  Buy Me a Coffee (`apriPaginaMembri(stanze: true)`).
- Il nome dell'ultima stanza (richiesta di carpa del 30 novembre: «non devi mettere sempre il nome»): aprendo il pannello,
  «Title» e «A line about it» arrivano già scritti con quelli dell'ultima stanza aperta su questo Mac, e si cambiano.
  «Show in Rooms for you» invece parte sempre spento: aprire la stanza a chiunque si sceglie ogni volta, un tocco, e
  ricordato acceso metterebbe fra le pubbliche una jam pensata per gli amici. Si ricorda dopo che una stanza col titolo
  si è aperta e dopo un titolo cambiato con la matita (un titolo tolto non cancella quello ricordato). Solo in locale,
  una chiave per account: UserDefaults `ultimaStanza.<id account>` = `{ titolo, riga }` (`Stato/UltimaStanza.swift`).
  Senza il diritto alle stanze pubbliche i campi non ci sono e il titolo ricordato non parte (resta per quando il
  diritto torna); se il diritto arriva col pannello aperto i campi compaiono già scritti. Prova:
  `PROVA_ULTIMA_STANZA=<titolo>|<riga>` (non scrive le preferenze; le catture non le scrivono mai).
- Le stanze in lista: `Scoperta.caricaStanze` (in `Stato/Scoperta.swift`) chiede `GET /v1/jams` al massimo ogni 30
  secondi (il server tiene la lista in cache 30 secondi; limitatore RL_SEARCH, 30 al minuto), anche quando il resto
  della Home è fatto da poco e non si rilegge: una stanza aperta adesso si consiglia subito, anche se è l'unica. Le
  tengono `Scoperta.stanze` (in ordine) e `stanzeProvate`; un altro account le svuota.
- Ordine sui gusti, fatto dal Mac (il server non confronta i gusti di nessuno): `RoomCloseness` in
  `Packages/PlayerCore/Sources/PlayerCore/Discovery/RoomCloseness.swift`. Ogni stanza porta `music` (gli artisti del
  brano in corso e dei successivi, 12 brani in tutto, contati, e fino a 6 `album_ids`). L'app ne fa una sintesi come la
  mia: artisti pesati per quanti brani hanno, generi dagli album che il Mac conosce (`Cronologia.generi`; di quelli che
  non conosce ne chiede al catalogo al massimo 6 per lettura, e li ricorda). La confronta con la mia sintesi
  (`TasteProfile.summary`, la stessa di «Share my taste» e della compatibilità con gli amici; rifatta al più ogni 10
  minuti o dopo 3 ascolti nuovi) come fa `TasteCompatibility` (coseni, 65% artisti e 35% generi, radice 0,6), ma col peso
  sempre fisso: i generi che una stanza non ha ancora (album non cercati) valgono zero, così trovarli può solo farla
  salire e una stanza coi generi sconosciuti non passa davanti a una coi generi noti. Da 0 a 100. Prima le più vicine; a pari punteggio,
  anche a zero o senza gusti miei, l'ordine del server: più persone dentro, poi le più nuove. Lo stesso ordine nella
  Home e nella pagina. Windows: stessa sintesi, stesso confronto (65% artisti e 35% generi, radice 0,6), stesso ordine.
- Home (`Viste/VistaHome.swift`): sezione «Rooms for you» subito dopo «Recently played», solo se c'è almeno una stanza,
  con «See all» accanto al titolo che apre la pagina Rooms.
- Pagina Rooms (`Viste/VistaStanze.swift`, `AppModel.Pagina.stanze`): una voce nella fila di icone a sinistra, «Rooms»,
  dopo Friends, con l'icona del pulsante della jam (`dot.radiowaves.left.and.right`). Titolo «Rooms» (34, come la
  classifica), sotto «Open jams anyone can join. The ones closest to your music come first.», poi la griglia delle
  stesse schede della Home (`SchedaStanza`), da 2 a 6 colonne mai più strette di 160, spazio 16. Si rilegge quando si
  apre e ogni minuto finché resta aperta. Senza stanze: icona, «No public rooms right now», «When someone opens a jam to
  everyone, it shows up here.» e una pillola quieta «Start a jam» che apre il pannello della jam. Scheda: copertina quadrata (l'artwork del
  brano, o la tinta dell'ospite con un segno quieto), in alto a sinistra la foto dell'ospite e «N listening» su una
  pillola 0A0A0C al 78%, sotto il titolo e «@ospite · riga». Il server dà solo il numero di chi ascolta, non i visi:
  si vede la foto dell'ospite. Un clic entra nella stanza (come un invito) e apre il pannello della jam SOLO se si è
  entrati. Se no il perché compare sulla copertina stessa, in basso, sulla stessa pillola scura (raggio 4, a 8 punti dal
  bordo della copertina di raggio 12), per 4 secondi: «Can't reach the server.», «This jam is full.», ... Un 404 (stanza
  chiusa, o un blocco con chi la ospita: per il server è lo stesso; anche il socket che trova la stanza chiusa dopo il
  biglietto) dice «This room isn't open anymore.» per 2,8 secondi e poi la scheda esce dalla fila (`Scoperta.togliStanza`).
  Avviso e attesa stanno in `Scoperta` per codice della stanza, non nella scheda: le schede del carosello sono per
  posto e la fila cambia ordine quando le stanze si rileggono (`togliStanza` le toglie dalla Home e dalla pagina).
- Il server toglie dai consigliati le stanze di chi non ha più il diritto (una membership finita senza nessuna donazione
  dietro) finché resta aperta, e tiene la lista uguale per tutti in cache per 30 secondi: titoli, persone, brani e
  musica possono essere vecchi di tanto.
- Titolo e riga si contano come li conta il server: code point, non caratteri (un'emoji con la pelle o una bandiera ne
  valgono più di uno). Il campo e quello che parte tagliano allo stesso modo, fra un carattere e l'altro
  (`JamListing.clipped`, `AnnuncioStanza.taglia`).
- `PATCH /v1/jams/:code` manda solo i campi cambiati (`JamVera.imposta`). Chi ospita senza il diritto una stanza che ha
  un titolo o è pubblica (l'ha ereditata, o ha perso il diritto) vede la matita, ma il riquadro sa solo togliere, come
  permette il server: «Show in Rooms for you» si spegne e basta (parte `{ "public": false }`, il titolo resta) con sotto
  «Only supporters can turn it back on»; «Title and line» con «Clear» toglie titolo, riga e consigliati; sotto «A new
  title or listing comes with any support» col cartellino «Supporters» che apre Buy Me a Coffee.
- Un server di prima apre la stanza e butta il titolo: il pannello lo dice, «This server doesn't support room titles
  yet» (la stanza resta aperta, senza titolo).

## A6. Classifica: la persona com'è sul profilo, il banner dei membri, la lastra degli amici

Richiesta di carpa del 30 novembre: nella classifica si vede la personalizzazione, e chi è membro (Buy Me a Coffee, o
founder) ha dietro la sua scheda il banner. Codice in `Viste/VistaClassifica.swift`; contratto in `docs/API.md`
(«Listening time, leaderboard, seasons»: ogni voce ha `look`).

- Dati: ogni voce di `GET /v1/leaderboard` e di `GET /v1/seasons` ha `look` = `{ avatar_ring, name_effect, theme,
  plate, banner, member }`, con le regole del profilo sui badge di oggi (anche per le stagioni chiuse). `plate`, gli
  stili dei membri dell'anello e `banner` solo con i bonus; il server li ha già tolti a chi non li ha. In PlayerCloud
  `LeaderboardEntry.look: LeaderboardLook?` (nullo da un server di prima: la voce si disegna come prima). L'app ne fa
  un `Profilo` ridotto (`Converti.aspetto`, `VoceClassifica.aspetto`). La mia voce fissata in fondo, fuori dai primi
  100, non ha `look`: l'aspetto viene dal mio `/v1/me`, col banner solo se `perks.member`.
- Si riusano i pezzi del profilo, alla misura della classifica: `FotoProfilo` (anello, temi Gold, Shadow, Neon,
  decorazione) a 68 punti per il primo, 56 per secondo e terzo, 34 nelle righe; `NomeProfilo` (carattere ed effetto)
  a 16, 14 e 13 punti, solo per chi ha scelto un carattere o un effetto (gli altri tengono il nome di sempre). Le tinte
  si calcolano col tema dell'app (`seguiNeutri: false`): il bianco e il nero non girano il tema della voce. Il bordo
  fra foto e anello prende il colore che la foto ha dietro: il piano sulla tessera, il fondo nella riga (il piano
  passandoci sopra o sulla mia), 0C0A10 al 90% sul banner. I badge del profilo nella classifica non c'erano e non ci
  sono: resta solo il badge della stagione sul podio.
- Podio: le decorazioni e l'anello Shadow escono dalla foto, quindi sopra e sotto la foto c'è spazio in più, uguale
  per le tre tessere (il massimo fra le tre: 20 unità da 88 per le figure, 28 per la corona, 12 punti per l'aura
  Shadow, 7 per gli altri anelli, meno i 10 punti che già ci sono), così il primo resta il più alto. Il nome ha
  un'altezza fissa (1,3 volte la misura) per tutti i caratteri: un nome in Serif o in Wide non cambia l'altezza della
  tessera.
- Banner (solo membri): copre la tessera o la riga, ritagliato per riempire, raggio della tessera (18) o della riga
  (14), niente dentro con un raggio suo. Sempre fermo: un fotogramma solo anche di un banner animato (`Immagine` con
  `anima: false`), decodificato una volta alla misura della voce e tenuto in memoria (`DepositoSequenze`). Velo 0C0A10:
  sulla tessera dall'alto in basso 0,58, 0,7 al 30%, 0,82 in fondo; nella riga da sinistra a destra 0,82, 0,68 a metà,
  0,78 a destra (passandoci sopra 0,1 in meno). Sul banner tutto il testo è quello del tema scuro, anche col tema
  chiaro (come la scheda con l'immagine dietro), il numero del posto in inchiostro2, le ore in inchiostro pieno.
- Bordo sul podio: chi ha un bordo dei membri (`plate`) lo ha attorno alla sua tessera come sul profilo
  (`BordoScheda` dietro, `BordoSchedaSopra` sopra, raggio 18). Il bordo dei membri prende il posto del filo d'accento
  di 1,5 punti che segna la mia tessera; sono io allora lo dice il numero del posto nel mio accento (sempre, per me,
  come nelle righe; sul banner l'accento è schiarito col bianco al 45%, se no sul velo non si legge). La tessera con
  il bordo Shadow sta sotto le altre (`zIndex`): l'aura passa dietro alle tessere accanto.
- Prestazioni: l'elenco è un `LazyVStack` (le righe fuori dallo schermo non esistono). Ogni tessera e ogni riga mette
  `effettiSpenti` quando esce dallo scorrimento (`onScrollVisibilityChange`): fermi i giri dei temi, la luce delle
  decorazioni, i nomi che si muovono, le immagini animate; il Neon si ferma già da sé. Tutta la pagina mette
  `effettiSpenti` con «Reduce motion» o «Reduce profile effects», come la pagina del profilo. Nessuna immagine nuova:
  i temi usano le immagini fatte una volta di `TemiMembri.swift` e `Insegna.swift`. Attenzione al tetto della cache
  degli anelli (`TelaTemi.anelli`, 12 immagini): con le foto a 88, 68, 56 e 34 punti è pieno; un'altra misura (il
  pannello della jam, per esempio) la svuota e la rifà di continuo, quindi va alzato insieme.
- Il deposito delle immagini (`DepositoSequenze` in `Design/ImmagineAnimata.swift`) teneva una decodifica per gradino
  di misura: la foto di una riga (34 punti) e quella del profilo (88) cadono nello stesso gradino, e la prima arrivata
  sarebbe servita anche all'altra, sgranata; lo stesso per un banner largo (profilo) e uno più alto (podio). Ora una
  decodifica si riusa solo se ha abbastanza pixel per la misura chiesta (`SequenzaImmagine.basta`); se no si
  decodifica di nuovo e la più grande prende il suo posto.
- Lastra degli amici: a destra della classifica la stessa `LastraAmici` della Home («Friends listening», larga 250
  più i margini, in alto a 70 punti, con l'invito alla jam), coi dati che l'app ha già (`app.amici`, l'attività degli
  amici che condividono). La classifica le lascia 286 punti a destra, come la Home, e con la lastra arriva fino a lei
  (senza, al massimo 1100 punti). Con la parte delle pagine più stretta di 1032 punti (finestra sotto 1104 circa) la
  lastra lì non c'è e la classifica prende tutta la larghezza (`AppModel.paginaLarga`, misurata in `Finestra`, cambia
  solo quando passa la soglia).

## A7. Le foto nella jam, con decorazione e tema

Scelta di carpa del 30 novembre 2026: nella jam ognuno si vede con la decorazione della foto e il tema dell'anello del
suo profilo, a tutti quelli nella stanza.

- Il server mette `avatar_ring` (`{ color, style, decoration? }` o `null`) in ogni persona di `people` (lo stato del
  WebSocket e `GET /v1/jams/:code`), con le stesse regole del profilo: la decorazione solo se i badge la aprono, uno
  stile dei membri (`gold`, `shadow`, `neon`) solo a chi ha i bonus dei membri, se no `solid` col suo colore. Si legge
  quando la persona entra: un anello cambiato dentro la stanza si vede rientrando. L'app disegna quello che arriva
  (`JamPerson.avatarRing`, `Converti.anello`, `Persona.anello`): il tema c'è solo se è arrivato.
- Codice: `FotoPersona` in `Design/EffettiProfilo.swift`. Disegna la foto del profilo intera (`FotoProfilo`, 88 punti,
  `init(persona:)`) e la rimpicciolisce alla misura voluta: bordo, linee, tema e figura restano nelle proporzioni della
  scheda (bande e temi sono in punti fissi, le figure in unità da 88) e le immagini dei temi sono quelle già in memoria.
  Fuori dalla scheda il bordo di 4 punti fra foto e anello è trasparente: fa da bordo la lastra. Senza anello resta la
  foto semplice (`Avatar`).
- Fila delle persone (`PannelloJam.persone`): foto 34 in colonne da 48 con 4 di spazio (sei colonne riempiono i 308 punti
  della lastra); oltre sei persone cinque foto e il «+N». Con almeno una decorazione 6 punti d'aria sopra la fila e 9
  fra foto e nome (invece di 5): le figure escono dal tondo fino a circa 0,4 volte il lato per parte. «You» e la corona
  restano come prima.
- Coda: la foto di chi ha messo il brano, 20 punti, la stessa `FotoPersona`, con 4 punti d'aria ai lati se ha un anello,
  ma ferma (`effettiSpenti`: la coda arriva a 200 righe; fermo il Neon è tutto acceso, i temi al loro angolo).
- Tutto si muove e si ferma come sul profilo (temi che girano, Neon col suo ritmo, fermi con «Reduce motion», «Reduce
  profile effects» e la finestra non attiva).

## B. Badge del primo posto del mese: aura «Raggi»

`season_champion` (Top listener), `RaggiCoppa` in `TemiMembri.swift`, dentro `DisegnoBadge` (`Design/BadgeDisegnati.swift`):
quindi c'è nella striscia della scheda, nel foglio dei badge e nel foglio del profilo. 24 raggi d'oro F2BE3C al 55%,
ognuno largo 3 gradi ogni 15, che sfumano solo lungo la lunghezza (entrano fra il 30% e il 46% del mezzo lato della tela,
escono dal 72% al 98%); tela 1,28 volte il lato del badge, così non toccano i badge accanto. Un giro in 18 secondi,
sempre; fermo col movimento ridotto. Piatto: nessun rilievo, nessun alone.

## C. Niente più «status»

Lo stato con l'emoji non si mostra più da nessuna parte (scheda, foglio, elenchi di amici, Home) e l'app non lo scrive
più. Il server lo conserva e altri client (Windows) lo mostrano: chi ne aveva uno non avrebbe più modo di toglierlo.
Per questo il primo salvataggio del profilo, se il profilo ha ancora uno status, manda `status: null`
(`ServerSociale.salva`); il client Windows deve fare lo stesso o tornare a mostrarlo con la possibilità di toglierlo.
Resta solo la nota di 24 ore (scheda «Note» del foglio, fumetto sopra la foto).

## D. Impostazioni

«Hide "Add a note" on my profile» (Appearance): sul proprio profilo, senza nota, il fumetto «Add a note» non c'è.
Una nota scritta si vede sempre. Solo locale: chiave UserDefaults `nascondiAggiungiNota` (`NotaVuota.chiave`).

## E. Le due tinte: grigi e peso

- `theme.mix`: intero 0-100, la parte della scheda coperta dal primo colore; manca = 50 e a 50 non si manda (un server
  di prima rifiuterebbe la chiave). Cursore «Balance» con «60 / 40» accanto.
- Come si disegna (`TintaProfilo` in `Design/EffettiProfilo.swift`): lungo il verso della sfumatura, la parte del
  secondo colore nel punto p (da 0 a 1) è smoothstep((p - (m - L/2)) / L) con m = mix/100 e L = min(0,5; 2m; 2(1-m)):
  a 50 il passaggio occupa la metà centrale della scheda, i due colori sono pieni in un quarto ciascuno; a 0 solo il
  secondo, a 100 solo il primo, fino all'ultima fermata compresa. Fermate in OKLCH: sedici in fila su tutta la scheda
  più nove dentro il passaggio, con i suoi due bordi esatti (`TintaProfilo.postiFermate`): a 5 o a 95 il passaggio dura
  un decimo della scheda e con le sole sedici si vedrebbe a gradini. Lo stesso per il cursore «Balance».
- Perché rosso e bianco davano quasi solo bianco (prima): il bianco decide la scheda chiara, e sulla scheda chiara ogni
  tinta aveva luce 0,91 e croma al massimo 0,055: il rosso diventava un rosa quasi bianco; in più la sfumatura andava da
  un capo all'altro, quindi ogni colore era pieno solo in un angolo. Ora un colore accanto a un grigio (bianco, nero o
  grigio) ha luce 0,78 (scheda chiara) o 0,42 (scura) e croma fino a 0,16: il rosso resta rosso. Due tinte vere restano
  come sulla tavola del profilo (0,91/0,85 e 0,33/0,24). Contrasti misurati sul rosso F71735 (luminanza relativa, come
  le regole WCAG): scheda chiara testo 8,8 a 1 e testo secondario 3,1 a 1; scheda scura 8,2 e 3,7.
- Grigi: accanto al cursore della tinta c'è un cursore dal bianco al nero (`CursoreGrigio`). Un grigio con luce OKLCH
  da 0,6 in su fa la scheda chiara, sotto scura; il grigio scelto resta quello, stretto nella fascia leggibile del tema:
  0,13-0,40 sulla scheda scura, 0,76-0,975 su quella chiara (ai bordi: testo 8,2 e 8,7 a 1, secondario 3,7 e 3,0).

## F. Ritaglio e rotazione prima di caricare (foto, banner, immagine della scheda)

`Viste/RitaglioImmagine.swift`. Si apre dentro il foglio del profilo (sopra, non un foglio a parte) appena si sceglie o
si lascia cadere un file.
- Spostare trascinando; zoom da 1 a 5 col cursore, col pizzico del trackpad o con la rotella; rotazione a quarti di
  giro coi tasti (sinistra, destra) e libera col gesto di rotazione del trackpad, che scatta sull'angolo retto entro
  4 gradi. «Cancel» e «Done». Con «Reduce motion» i quarti di giro non si animano.
- Forma sopra l'immagine: cerchio di 260 punti (foto), rettangolo 440 × 157 (banner, 330:118 come sulla scheda),
  190 × 355 (scheda, 300:560). Fuori dalla forma un velo nero al 50%.
- Zoom 1 = la scala più piccola per cui l'immagine girata copre la forma: max((w·|cos|+h·|sin|)/W, (w·|sin|+h·|cos|)/H)
  (w, h la forma; W, H i pixel dell'immagine). Lo spostamento si stringe nelle coordinate dell'immagine girata: niente
  angoli vuoti a nessun angolo (`GeometriaRitaglio`).
- File che parte: pixel ruotati davvero (l'EXIF si applica quando si apre, `kCGImageSourceCreateThumbnailWithTransform`,
  e si scrive orientamento 1), foto 512 × 512, banner 1500 × 536, scheda 900 × 1680, mai più grande dei pixel veri;
  JPEG qualità 0,88 senza trasparenza, PNG con. Il server guarda solo il peso (4 MB foto, 8 MB banner e sfondo).
- GIF, WebP e APNG animate: niente ritaglio né rotazione; il riquadro le mostra centrate e lo dice («Animated images
  can't be cropped or rotated. It will be centered as it is.»); si carica il file com'è. Animata vuol dire GIF, PNG o
  WebP con più fotogrammi E il ritardo fra i fotogrammi nei metadati: un HEIC con più immagini, un JPEG MPO o un TIFF a
  più pagine si ritagliano dalla prima immagine come le altre (`ImmagineDaRitagliare.animata`).
- I file ritagliati stanno nella cartella temporanea, sotto `ritagli`: uno si cancella appena caricato (solo se sta
  proprio lì: un file scelto da chi usa l'app non si tocca mai), e la cartella si svuota all'avvio dell'app vera (non
  nelle catture e nelle prove, che userebbero la stessa cartella mentre l'app è aperta). `CartellaRitagli`.
- La rotella ingrandisce solo sopra l'immagine, nella finestra del foglio: altrove l'evento torna com'era e scorre il
  resto (una vista AppKit vuota dietro il riquadro, `ZonaRotellaVista`, dice se l'evento cade lì).

## Prove e catture (solo DEBUG)

- Pacchetti: PlayerCloud 247 → 259 prove (`Tests/PlayerCloudTests/MembersTests.swift`, fixture nuove `me_members.json`,
  `jams_public.json`, `jam_get_listing.json`); PlayerCore 257 → 259 (`TasteTests`: affinità e ordine delle stanze).
  Dopo la revisione PlayerCloud 261: `PATCH` della stanza coi soli campi dati e il taglio in code point. Con le stanze
  per chi dona (30 novembre): PlayerCloud 269 (`perks.rooms` e il ripiego su `member`, `supporters_only`, `music`,
  `avatar_ring` delle persone), PlayerCore 265 (`RoomClosenessTests`). Catture: `SCATTO_VISTA=stanze` (la pagina
  Rooms), `PROVA_STANZE=una` (una sola stanza, la più lontana dai gusti di prova: si consiglia lo stesso),
  `PROVA_SOSTEGNO=caffe` (il mio profilo con supporter e basta: stanze pubbliche sì, temi del profilo no),
  `PROVA_JAM_GENTE=<n>` (quanti amici nella jam di prova, di base 5; ognuno con l'anello del suo profilo di prova).
- Ritaglio senza finestre: `PROVA_RITAGLIO_TEST=<file.json>` fa un'immagine asimmetrica 400 × 200 (metà rossa, metà
  blu, quadrato verde in alto a sinistra), la ritaglia e la ruota a 0, 90, 180, 270 e 30 gradi, rilegge i byte salvati e
  controlla i colori ai posti giusti, più un JPEG con EXIF 6 che deve aprirsi dritto e uscire con orientamento 1; poi
  GIF e APNG a due fotogrammi (animate), GIF di un fotogramma, TIFF a due pagine e HEIC a due immagini (non animate),
  e la cancellazione del ritaglio (sì nella cartella dei ritagli, no fuori). 25 controlli, uscita 0 se tutti passano.
- Catture: `PROVA_BORDO=gold|shadow|neon|none`, `PROVA_ANELLO=gold|shadow|neon|line|double|none` (`dither` vale
  ancora `neon`), `PROVA_INSEGNA_T=<secondi>` (il Neon fermo a quel punto del giro di 7: 0 tutto brace, 0,7 acceso in
  alto, 1,6 la figura che si accende, 3 tutto acceso, 5,3 spento in alto), `PROVA_SFONDO=1`
  (immagine dietro la scheda), `PROVA_VELO`, `PROVA_SFOCATURA`, `PROVA_MIX`, `PROVA_TINTE=F71735,FFFFFF`, `PROVA_GIRO=<gradi>`
  (temi fermi a quell'angolo), `PROVA_NASCONDI_NOTA=1`, `PROVA_JAM=titolo`, `PROVA_STANZE=nessuna`,
  `PROVA_SCORRI=membri` (il foglio scorre ai bonus), `PROVA_INTERA=1`, `PROVA_RITAGLIO=<file>` con
  `PROVA_RITAGLIO_FORMA=foto|banner|scheda`, `PROVA_RITAGLIO_ANGOLO`, `PROVA_RITAGLIO_ZOOM`, `PROVA_BIO=<testo>`
  (un'altra altezza di scheda), `PROVA_ENTRA_STANZA=<codice>` (un clic su quella scheda di «Rooms for you») con
  `PROVA_STANZA_CHIUSA=<codice>` (risponde 404) o `PROVA_STANZA_RETE=<codice>` (server irraggiungibile) e
  `PROVA_AVVISO_FERMO=1` (l'avviso non va via), `PROVA_CAMBIA_ANNUNCIO=1` (il riquadro della matita aperto),
  `PROVA_SENZA_BADGE=1` (il mio profilo senza bonus). Nel mondo di prova il mio
  profilo è founder con bordo Gold e anello Shadow, @tommi.wav è membro con bordo Neon e anello Gold, e ci sono
  quattro stanze pubbliche.
- Classifica (A6): `SCATTO_VISTA=classifica`, con `PROVA_STAGIONE=<YYYY-MM>` una stagione passata (in quella del mese
  scorso sono primo, in quella di due mesi fa sono 143° e la mia riga resta fissata in fondo). Le persone di prova
  sono vestite come i loro profili inventati (`MondoProva.vestito`, lo stesso per profilo e classifica): fra i primi
  quindici del mese ci sono tre membri col banner e un anello per tema (@gaiagain Neon, @mattiamono Gold, @pietro_b
  Shadow), altri con le sole decorazioni, altri semplici. Io sono terzo, con `PROVA_BORDO` e `PROVA_ANELLO` per il tema.
  Una misura alta (`SCATTO_MISURA=1440x3300`) mostra tutte le righe; `1080x800` la pagina senza la lastra degli amici.

## Da sapere prima di pubblicare

- Stanze per chi dona, `music` e `avatar_ring` nella jam (30 novembre): prima il Worker nuovo, poi le app. Con un server
  di prima l'app nuova funziona come prima: `perks.rooms` manca e vale `member`, `music` manca e l'ordine resta quello
  del server, `avatar_ring` manca e le foto restano semplici. Niente migrazioni.

- Prima il server (commit 7105c19 della sessione del server), poi le app: il server online di adesso rifiuta `theme.mix`
  diverso da 50 e gli anelli `gold`/`shadow`/`dither` (tutto il salvataggio del profilo fallisce) e butta `plate`.
- Neon: prima il Worker nuovo (accetta `neon` e `dither`, manda `neon`), poi `migrations/2026-11-30-neon.sql` (si può
  rilanciare), poi le app. Un Worker di prima rifiuta `neon`: l'app nuova contro il server di prima non salva il
  profilo con un tema Neon. I client installati prima del Neon ricevono `neon`, che non conoscono: niente bordo e
  anello semplice finché non si aggiornano.
- Chi è membro e aveva già un `background` salvato (dall'app di prima, quando era lo sfondo della pagina) passa da solo
  a «Whole card»; l'app di prima scriveva sempre `card.opacity` 1, quindi il velo è il più scuro finché non lo cambia.

## Non provato

- Niente con le mani: gesti di rotazione e pizzico, rotella, trascinamento nel ritaglio, cursori, aperture di Buy Me a
  Coffee. Le catture sono ferme (un fotogramma); i giri, i respiri e il ritmo del Neon non sono stati misurati con
  Instruments né guardati in movimento (nelle catture la finestra non è attiva: il Neon è fermo e tutto acceso, o
  fermo dove dice `PROVA_INSEGNA_T`).
- Niente contro il server vero (stanze pubbliche, `perks`, 403 `members_only` e `supporters_only`, `music`,
  `avatar_ring` nella jam): solo contro le forme del contratto, le prove del server e il mondo di prova. Per la classifica
  (A6) il server ha le sue prove (`server/test/leaderboard.test.mjs`) e PlayerCloud la decodifica di `look`; l'app l'ha
  vista solo coi dati di prova.
- Classifica: lo scorrimento di una lista lunga non è stato misurato con Instruments; il passaggio del puntatore sulle
  righe col banner (il velo che si apre) e il riquadro della lastra che compare e sparisce allargando la finestra non
  sono stati guardati in movimento.
- L'aggiornamento senza riavviare è provato solo nel mondo di prova (`PROVA_DIVENTA_MEMBRO`, catture del foglio e del
  profilo): il giro col server vero (webhook, notifica `badge`, ritorno dal browser, 10 secondi per 10 minuti) no,
  perché il webhook in produzione non è ancora configurato.
