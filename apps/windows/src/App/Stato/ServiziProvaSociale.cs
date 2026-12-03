// Traduzione di apps/mac/Sources/App/Stato/ServiziProvaSociale.swift, allineata al commit 09be766.
// Amici, profili, classifica, account, jam e impostazioni di prova: un piccolo mondo inventato che vive in memoria,
// abbastanza vero da disegnarci sopra e da provare ogni gesto. Da sostituire, un servizio alla volta, con quelli veri.
using PlayerModels;

namespace App.Stato;

/// <summary>
/// Il mondo di prova: persone, amicizie, il mio profilo. I servizi di prova leggono e scrivono qui. Sul Mac è uno solo
/// per tutta l'app; qui ce n'è uno per ogni insieme di servizi, così due prove non si passano lo stato.
/// </summary>
public sealed class MondoProva
{
    public sealed record Materiale(IReadOnlyList<Track> Brani, IReadOnlyList<Album> Album);

    public IReadOnlyList<Persona> Persone { get; }
    public List<string> Amici { get; }
    public List<string> Ricevute { get; }
    public List<string> Inviate { get; }
    public Riservatezza Riservatezza { get; set; } = new();
    public ProvaAccount? Conto { get; set; }

    readonly CatalogoPubblico pubblico;
    Profilo? mio;
    Task<Materiale>? scarico;
    Materiale? pronto;

    static readonly uint[] Tinte = [0xFFB199, 0xB6D7A8, 0xA7C7FF, 0xE8C1FF, 0xF2C66D, 0xB7E0D2, 0xF4A9C0, 0xCDB8F0, 0xE6B58F, 0xBFD7EA];

    public MondoProva(CatalogoPubblico pubblico)
    {
        this.pubblico = pubblico;
        (string Nome, string Handle)[] nomi =
        [
            ("Giulia", "giuli"), ("Tommi", "tommi.wav"), ("Sara", "sarabanda"), ("Leo", "leo_nardo"), ("Marta", "martaviola"),
            ("Nico", "nico.fm"), ("Elena", "elenoir"), ("Pietro", "pietro_b"), ("Chiara", "chiaroscuro"), ("Dario", "dario.exe"),
            ("Bea", "beatape"), ("Luca", "lucabasso"), ("Irene", "irene.mp3"), ("Fede", "fedeloop"), ("Anna", "annalog"),
            ("Samu", "samu_808"), ("Viola", "violavinile"), ("Ale", "ale.side_b"), ("Greta", "gretagroove"), ("Mattia", "mattiamono"),
            ("Noemi", "noemi.flac"), ("Davide", "davidub"), ("Alice", "alice_in_fm"), ("Simo", "simosynth"), ("Carlo", "carlotape"),
            ("Emma", "emmaecho"), ("Jacopo", "jacopolo"), ("Sofia", "sofiastereo"), ("Ricky", "ricky.rec"), ("Linda", "lindalento"),
            ("Teo", "teotempo"), ("Gaia", "gaiagain"), ("Fra", "fra_delay"), ("Michi", "michimix"), ("Olga", "olga.ogg"),
            ("Enea", "eneanalog"), ("Bianca", "biancanoise"), ("Pablo", "pablopad"), ("Zoe", "zoezero"), ("Ivan", "ivanvibe"),
        ];
        Persone = nomi.Select((n, posto) => new Persona { Id = n.Handle, Handle = n.Handle, Nome = n.Nome, Colore = Tinte[posto % Tinte.Length] }).ToList();
        Amici = Persone.Take(11).Select(p => p.Handle).ToList();
        Ricevute = [Persone[12].Handle, Persone[13].Handle];
        Inviate = [Persone[14].Handle, Persone[15].Handle];
    }

    // MARK: Copertine e titoli

    /// <summary>Chi ha già copertine e titoli (le classifiche del catalogo) li passa qui e si evita di scaricarli due volte.</summary>
    public void Usa(IReadOnlyList<Track> brani, IReadOnlyList<Album> album)
    {
        if (brani.Count == 0 || album.Count == 0) return;
        pronto = new Materiale(brani, album);
    }

    public async Task<Materiale> MaterialeDiProva()
    {
        if (pronto is not null) return pronto;
        scarico ??= Scarica();
        var preso = await scarico;
        pronto ??= preso;
        return pronto;
    }

    async Task<Materiale> Scarica()
    {
        var tracce = await pubblico.Brani("/chart/0/tracks?limit=24");
        var album = await pubblico.Dischi("/chart/0/albums?limit=16");
        // senza rete: titoli inventati e niente copertine, le pagine si disegnano lo stesso
        if (tracce.Count == 0)
        {
            string[] titoli = ["Viale d'inverno", "Luce bassa", "Tangenziale est", "Nastro due", "Mare fermo", "Quasi casa", "Nove e un quarto",
                               "Finestre", "Controluce", "Passo lento", "Radio accesa", "Lato B"];
            tracce = titoli.Select((titolo, posto) => new Track
            {
                Key = TrackKey.Provider("prova", posto.ToString()), Title = titolo, Artists = [new ArtistRef("Orchestra di prova")],
                Album = new AlbumRef("Prove"), DurationMs = 180_000 + posto * 7_000,
            }).ToList();
        }
        if (album.Count == 0)
        {
            album = new[] { "Prove", "Stanze", "Notturni", "Piano terra", "Domeniche", "Corsie", "Sale d'attesa", "Vetri", "Binari", "Cortili" }
                .Select((t, i) => new Album { Id = $"prova{i}", Title = t, Artists = [new ArtistRef("Orchestra di prova")] }).ToList();
        }
        return new Materiale(tracce, album);
    }

    // MARK: Persone

    public Persona Io => new()
    {
        Id = "io", Handle = Conto?.Account?.Handle ?? mio?.Handle ?? "carpa", Nome = mio?.Nome ?? Conto?.Account?.Nome ?? "carpa",
        Foto = mio?.Foto, Colore = mio?.Sfumatura.FirstOrDefault() ?? Design.Tema.AccentoBase, Amicizia = StatoAmicizia.Io,
    };

    public StatoAmicizia Amicizia(string handle) =>
        Amici.Contains(handle) ? StatoAmicizia.Amico : Ricevute.Contains(handle) ? StatoAmicizia.RichiestaRicevuta
        : Inviate.Contains(handle) ? StatoAmicizia.RichiestaInviata : StatoAmicizia.Nessuno;

    public Persona? PersonaDi(string handle) => Persone.FirstOrDefault(p => p.Handle == handle) is { } p ? p with { Amicizia = Amicizia(handle) } : null;

    /// <summary>
    /// Note veloci inventate per qualche amico (con scadenze da qui a poche ore) e, per una, la stanza che ospita: così
    /// profili ed elenchi si vedono vivi.
    /// </summary>
    public Vivo VivoDi(string handle)
    {
        var ora = DateTimeOffset.Now;
        DateTimeOffset Dopo(double ore) => ora.AddHours(ore);
        return handle switch
        {
            "giuli" => new Vivo { Nota = new NotaVeloce("new Khruangbin on repeat", Dopo(21)) },
            "sarabanda" => new Vivo { Nota = new NotaVeloce("anyone up for a jam tonight?", Dopo(12)), Stanza = "K7RM2X" },
            "martaviola" => new Vivo { Nota = new NotaVeloce("back from Lisbon, send me your fado", Dopo(9)) },
            "elenoir" => new Vivo { Nota = new NotaVeloce("on a diet of only B-sides", Dopo(4)) },
            _ => new Vivo(),
        };
    }

    /// <summary>Cosa ascolta un amico, con dov'era arrivato e quando l'ha detto: i primi quattro suonano, il quinto è in pausa.</summary>
    public AscoltoVivo? AscoltoDi(string handle, IReadOnlyList<Track> brani)
    {
        var posto = Amici.IndexOf(handle);
        if (posto is < 0 or >= 6 || brani.Skip(4 + posto).FirstOrDefault() is not { } brano) return null;
        var suona = posto < 4;
        double[] dove = [71, 48, 133, 20, 97, 12];
        // chi ha detto «suona» lo ha detto da pochi secondi; chi è in pausa da un po'
        var fa = suona ? TimeSpan.FromSeconds(6) : posto == 4 ? TimeSpan.FromSeconds(240) : TimeSpan.FromHours(4);
        return new AscoltoVivo(brano, suona, dove[posto], DateTimeOffset.Now - fa);
    }

    /// <summary>Vero se gli amici vedrebbero cosa ascolto: condivisione accesa e niente sessione privata.</summary>
    bool CondivideAscolto => Riservatezza.CondividiAscolto && !Riservatezza.SessionePrivata;

    /// <summary>Il mio profilo com'è adesso: le visite e la scheda dell'ascolto seguono la riservatezza.</summary>
    Profilo ConRiservatezza(Profilo p) => p with { Visite = Riservatezza.MostraVisite ? 2418 : null, Vivo = p.Vivo with { Condivide = CondivideAscolto } };

    // MARK: Stagioni

    /// <summary><c>2026-11</c> per il mese di oggi, spostato di qualche mese.</summary>
    public static string StagioneDi(int mesiFa = 0)
    {
        var giorno = DateTime.Now.AddMonths(-mesiFa);
        return $"{giorno.Year:0000}-{giorno.Month:00}";
    }

    /// <summary>Il primo istante del mese dopo quello della stagione.</summary>
    public static DateTimeOffset Fine(string stagione)
    {
        var parti = stagione.Split('-').Select(p => int.TryParse(p, out var n) ? n : 1).ToArray();
        var inizio = new DateTime(parti.FirstOrDefault(2026), parti.LastOrDefault(1), 1, 0, 0, 0, DateTimeKind.Local);
        return new DateTimeOffset(inizio.AddMonths(1));
    }

    public Stagione Classifica(string? richiesta, bool soloAmici)
    {
        var corrente = StagioneDi();
        var id = richiesta ?? corrente;
        string[] passate = [StagioneDi(1), StagioneDi(2)];
        // ogni mese un ordine diverso, sempre lo stesso a ogni apertura
        var passo = id == corrente ? 7 : (id == passate[0] ? 11 : 13);
        var ordine = Enumerable.Range(0, Persone.Count).Select(i => Persone[(i * passo + 3) % Persone.Count]).ToList();
        // dove sto io: terzo questo mese, primo il mese scorso, lontano due mesi fa
        var mioPosto = id == corrente ? 3 : (id == passate[0] ? 1 : 143);

        var voci = new List<VoceClassifica>();
        var posto = 1;
        foreach (var persona in ordine)
        {
            if (posto == mioPosto) { voci.Add(new VoceClassifica(posto, Io, Secondi(posto, passo), AspettoIo())); posto++; }
            voci.Add(new VoceClassifica(posto, persona with { Amicizia = Amicizia(persona.Handle) }, Secondi(posto, passo), AspettoDiProva(persona, posto)));
            posto++;
        }
        var mia = voci.FirstOrDefault(v => v.Persona.Amicizia == StatoAmicizia.Io) ?? new VoceClassifica(mioPosto, Io, 4 * 3600 + 38 * 60, AspettoIo());
        if (soloAmici)
        {
            var cerchia = voci.Where(v => v.Persona.Amicizia is StatoAmicizia.Amico or StatoAmicizia.Io).ToList();
            voci = cerchia.Select((v, i) => v with { Posto = i + 1 }).ToList();
            // fuori dalla lista generale ma ultimo fra gli amici
            if (mioPosto > 100) voci.Add(new VoceClassifica(voci.Count + 1, Io, mia.Secondi, AspettoIo()));
            mia = voci.FirstOrDefault(v => v.Persona.Amicizia == StatoAmicizia.Io) ?? mia;
        }
        return new Stagione(id, Fine(id), id != corrente, voci, Riservatezza.InClassifica ? mia : null);
    }

    /// <summary>
    /// Come si vestono alcune voci della classifica di prova, per vederle nelle prove e negli scatti: tre membri col banner e
    /// un bordo per tema (Gold, Shadow, Neon), uno col banner sulla riga e due con l'anello e il nome del profilo.
    /// </summary>
    Profilo? AspettoDiProva(Persona p, int posto)
    {
        var album = pronto?.Album ?? [];
        Uri? Banner(int i) => album.Count == 0 ? null : album[i % album.Count].Artwork;
        Profilo Base() => new() { Nome = p.Nome, Handle = p.Handle, Id = p.Id, Foto = p.Foto, Accento = p.Colore };
        return posto switch
        {
            1 => Base() with { Membro = true, Banner = Banner(5), Bordo = "gold", Effetto = Profilo.EffettoNome.Luccichio,
                               Carattere = Profilo.CarattereNome.Serif, Sfumatura = [0xF2C14E, 0xD07AA8], AnelloFoto = new Profilo.Anello(0xF2C14E) },
            2 => Base() with { Membro = true, Banner = Banner(9), Bordo = "shadow", Effetto = Profilo.EffettoNome.Onda, Sfumatura = [0x8B5CF6, 0xD07AA8] },
            4 => Base() with { Membro = true, Banner = Banner(12), Sfumatura = [0x6E7FD8, 0xD07AA8] },
            5 => Base() with { AnelloFoto = new Profilo.Anello(0xA7C7FF, true), Effetto = Profilo.EffettoNome.Tinta, Sfumatura = [0x3B82F6, 0x60A5FA] },
            7 => Base() with { Membro = true, Banner = Banner(15), Bordo = "neon", Carattere = Profilo.CarattereNome.Wide },
            _ => null,
        };
    }

    /// <summary>La mia voce: sono un membro, con il banner e il bordo Neon.</summary>
    Profilo AspettoIo()
    {
        var album = pronto?.Album ?? [];
        return new Profilo
        {
            Nome = Io.Nome, Handle = Io.Handle, Id = Io.Id, Foto = Io.Foto, Accento = Io.Colore, Membro = true, Bordo = "neon",
            Banner = album.Count == 0 ? null : album[7 % album.Count].Artwork, Sfumatura = [0x6E7FD8, 0xD07AA8],
        };
    }

    /// <summary>I secondi di ascolto di chi sta a un certo posto: scendono piano, con qualche minuto di scarto.</summary>
    static int Secondi(int posto, int seme) => posto switch
    {
        1 => 71 * 3600 + 40 * 60,
        2 => 68 * 3600 + 5 * 60,
        3 => 64 * 3600 + 12 * 60,
        _ => (int)(221_000 * Math.Pow(0.945, posto - 4)) - posto * seme * 131 % 900,
    };

    // MARK: Profili

    public async Task<Profilo> MioProfilo()
    {
        if (mio is not null) return ConRiservatezza(mio);
        var m = await MaterialeDiProva();
        if (mio is not null) return ConRiservatezza(mio);
        var album = m.Album; var brani = m.Brani;
        var scorsa = StagioneDi(1);
        static DateTimeOffset Giorno(int a, int me, int g) => new(new DateTime(a, me, g));
        Badge[] ottenuti =
        [
            new("founder", Ottenuto: Giorno(2026, 3, 2)), new("early_supporter", Ottenuto: Giorno(2026, 3, 2)),
            new("season_champion", scorsa, 1, Ottenuto: Fine(scorsa)), new("streak_30", Ottenuto: Giorno(2026, 10, 16)),
            new("host", Ottenuto: Giorno(2026, 9, 21)), new("member", Livello: 2, Ottenuto: Giorno(2026, 6, 1)),
            new("minutes_10k", Ottenuto: Giorno(2026, 8, 4)), new("curator", Ottenuto: Giorno(2026, 7, 19)),
            new("mover", Ottenuto: Giorno(2026, 3, 5)), new("minutes_1k", Ottenuto: Giorno(2026, 3, 20)),
            new("streak_7", Ottenuto: Giorno(2026, 9, 23)),
        ];
        var miaVoce = Classifica(null, false).Io;
        Uri? Copertina(int posto) => album.Count > posto ? album[posto].Artwork : null;
        mio = new Profilo
        {
            Nome = "carpa", Handle = Conto?.Account?.Handle ?? "carpa", Bio = "Warm synths, round bass, records to play all the way through.",
            Foto = Copertina(8), Banner = Copertina(7), Sfumatura = [0x6E7FD8, 0xD07AA8], Badge = ottenuti.Take(6).ToList(),
            Vetrina = album.Skip(2).Take(4).ToList(), Amici = Amici.Count, OreStagione = (miaVoce?.Secondi ?? 0) / 3600,
            PostoStagione = miaVoce?.Posto, GiorniDiFila = 41, Id = "io", Amicizia = StatoAmicizia.Io, BadgeOttenuti = ottenuti,
            Avanzamento = new Profilo.Progressi(14_820, 41, 64, 12), Sfondo = Copertina(4), SchedaOpacita = 0.82, SchedaSfocatura = 18,
            Accento = 0x6E7FD8, AnelloFoto = new Profilo.Anello(0x6E7FD8), Inni = brani.Skip(2).Take(3).ToList(), Luogo = "Milano",
            Pronomi = "he/him", Discord = "carpa",
            Legami =
            [
                new("sito", new Uri("https://carpa.example.com")), new("social", new Uri("https://social.example.com/@carpa")),
                new("codice", new Uri("https://code.example.com/carpa")),
            ],
            Playlist = new[] { "notti in tangenziale", "buonumore", "da corsa" }.Zip(album.Skip(2)).Select(z => new Profilo.Lista(z.First, z.First, z.Second.Artwork)).ToList(),
        };
        return ConRiservatezza(mio);
    }

    public void ImpostaMio(Profilo profilo) => mio = profilo;

    /// <summary>Il profilo di un'altra persona: inventato a partire dal suo posto nell'elenco, sempre uguale.</summary>
    public async Task<Profilo> ProfiloDi(string handle)
    {
        var posto = Persone.ToList().FindIndex(p => p.Handle == handle);
        if (posto < 0) throw new Avviso("Can't find anyone with this name.");
        var persona = Persone[posto];
        var m = await MaterialeDiProva();
        string[] frasi = ["Whole records, closed headphones, no skipping.", "Four on the floor at night, pianos in the morning.",
                          "I collect B-sides and train rides.", "Here for the Friday jams.", "More bass, please.",
                          "I listen to everything, remember little, save it all.", "Crooked guitars and close voices.", "I make a playlist for every season."];
        string[] citta = ["Bologna", "Torino", "Roma", "Napoli", "Bari", "Genova", "Firenze", "Padova"];
        string[] nomiListe = ["domenica lenta", "in treno", "per cucinare", "solo bassi", "cassa dritta", "da leggere", "pioggia sui vetri", "prima di uscire"];
        var voce = Classifica(null, false).Voci.FirstOrDefault(v => v.Persona.Handle == handle);
        var scorsa = StagioneDi(1);
        // le classifiche del Mac hanno dieci voci per tipo: le stesse dieci qui, così i profili inventati sono gli stessi
        var album = m.Album.Take(10).ToList(); var brani = m.Brani.Take(10).ToList();

        var badge = new List<Badge>();
        if (posto < 20) badge.Add(new Badge("early_supporter"));
        if (posto % 4 == 0) badge.Add(new Badge("season_podium", scorsa, 2 + posto % 2, Ottenuto: Fine(scorsa)));
        badge.Add(new Badge(posto % 3 == 0 ? "streak_30" : "streak_7"));
        if (posto % 2 == 0) badge.Add(new Badge("minutes_10k"));
        if (posto % 5 == 0) badge.Add(new Badge("curator"));
        if (posto % 6 == 1) badge.Add(new Badge("member", Livello: 1 + posto % 3));

        static IReadOnlyList<T> Giro<T>(IReadOnlyList<T> elenco, int inizio, int quanti) =>
            elenco.Count == 0 ? [] : Enumerable.Range(0, Math.Min(quanti, elenco.Count)).Select(i => elenco[(inizio + i) % elenco.Count]).ToList();
        Uri? Copertina(int i) => album.Count == 0 ? null : album[i % album.Count].Artwork;
        Track? Brano(int i) => brani.Count > i ? brani[i] : null;

        var amico = Amici.Contains(handle);
        var ascolta = Amici.IndexOf(handle);
        var profilo = new Profilo
        {
            Nome = persona.Nome, Handle = persona.Handle, Bio = frasi[posto % frasi.Length],
            Banner = posto % 3 == 1 ? Copertina(posto + 5) : null,
            Sfumatura = [persona.Colore, Tinte[(posto + 3) % Tinte.Length]], Verso = 100 + posto * 23 % 120,
            Badge = badge, Vetrina = Giro(album, posto * 3, 3 + posto % 4), Amici = 12 + posto * 3,
            OreStagione = (voce?.Secondi ?? 0) / 3600, PostoStagione = voce?.Posto, GiorniDiFila = 3 + posto * 5 % 60,
            Id = persona.Id, Amicizia = Amicizia(handle), BadgeOttenuti = badge, Accento = persona.Colore,
            Luogo = posto % 2 == 0 ? citta[posto / 2 % citta.Length] : "",
            Pronomi = posto % 3 == 0 ? (posto % 2 == 0 ? "she/her" : "he/him") : "",
            Playlist = Giro(Enumerable.Range(0, nomiListe.Length).ToList(), posto, 2 + posto % 3)
                .Select(i => new Profilo.Lista($"{handle}-{i}", nomiListe[i], Copertina(i + posto))).ToList(),
            InComune = amico ? Amici.Select((h, i) => (h, i)).Where(x => x.h != handle && (x.i + posto) % 3 == 0).Select(x => PersonaDi(x.h)).OfType<Persona>().ToList() : [],
            Ascolta = amico && ascolta is >= 0 and < 6 ? Brano(4 + ascolta) : null,
            Suona = amico && ascolta is >= 0 and < 4,
            // come il server: gli amici che suonano si possono ascoltare (la scelta di base è «amici»)
            PuoiAscoltare = amico && ascolta is >= 0 and < 4,
            // per un amico la nota, la stanza e cosa ascolta con la posizione, per la scheda dell'ascolto
            Vivo = amico ? VivoDi(handle) with { Ascolto = AscoltoDi(handle, brani) } : new Vivo(),
        };
        // qualcuno si è sbizzarrito, per vedere ogni personalizzazione
        return posto switch
        {
            0 => profilo with
            {
                Banner = Copertina(6), Sfondo = Copertina(9), SchedaOpacita = 0.78, SchedaSfocatura = 22, Effetto = Profilo.EffettoNome.Tinta,
                Carattere = Profilo.CarattereNome.Grotesk, AnelloFoto = new Profilo.Anello(persona.Colore, true), Inni = Brano(7) is { } b0 ? [b0] : [],
                Visite = 1206, Legami = [new("sito", new Uri("https://giulia.example.com")), new("video", new Uri("https://video.example.com/giuli"))],
            },
            1 => profilo with { Effetto = Profilo.EffettoNome.Luccichio, AnelloFoto = new Profilo.Anello(persona.Colore), Inni = Brano(9) is { } b1 ? [b1] : [], Visite = 418 },
            2 => profilo with { Effetto = Profilo.EffettoNome.Sfumato, Carattere = Profilo.CarattereNome.Serif, Visite = 96 },
            3 => profilo with { Effetto = Profilo.EffettoNome.Rilievo, Carattere = Profilo.CarattereNome.Wide, Inni = Brano(11) is { } b3 ? [b3] : [] },
            _ => profilo,
        };
    }
}

// MARK: - Amici, profili, classifica

public sealed class ProvaSociale(MondoProva mondo) : IServizioSociale
{
    public async Task<IReadOnlyList<AmicoInAscolto>> AmiciInAscolto()
    {
        var brani = (await mondo.MaterialeDiProva()).Brani;
        return mondo.Amici.Take(6).Select((handle, posto) => mondo.PersonaDi(handle) is { } p
            ? new AmicoInAscolto(p.Id, p.Nome, p.Handle, p.Foto, p.Colore, brani.Skip(4 + posto).FirstOrDefault(), posto < 4)
            {
                Vivo = mondo.VivoDi(handle) with { Ascolto = mondo.AscoltoDi(handle, brani) },
            }
            : null)
            .OfType<AmicoInAscolto>().ToList();
    }

    public Task<IReadOnlyList<Persona>> Amici() => Task.FromResult<IReadOnlyList<Persona>>(mondo.Amici.Select(mondo.PersonaDi).OfType<Persona>().ToList());

    /// <summary>Nella prova si segue un amico che sta suonando qualcosa; gli altri non si possono seguire.</summary>
    public async Task<SessioneAscolto?> Sessione(string handle)
    {
        var amico = (await AmiciInAscolto()).FirstOrDefault(a => a.Handle == handle);
        if (amico?.Vivo.Ascolto is not { } ascolto || mondo.PersonaDi(handle) is not { } persona) return null;
        return new SessioneAscolto(persona, ascolto.Brano, ascolto.Suona, ascolto.PosizioneOra(), 1);
    }

    public Task<IReadOnlyList<RichiestaAmicizia>> Richieste() => Task.FromResult<IReadOnlyList<RichiestaAmicizia>>(
        mondo.Ricevute.Select(mondo.PersonaDi).OfType<Persona>().Select(p => new RichiestaAmicizia(p.Id, p, true))
            .Concat(mondo.Inviate.Select(mondo.PersonaDi).OfType<Persona>().Select(p => new RichiestaAmicizia(p.Id, p, false))).ToList());

    public Task ChiediAmicizia(string scritto)
    {
        var handle = scritto.Trim().Trim('@').ToLowerInvariant();
        if (handle.Length == 0) throw new Avviso("Enter the name of the person you want to add.");
        if (handle == mondo.Io.Handle) throw new Avviso("That's you.");
        if (mondo.Persone.All(p => p.Handle != handle)) throw new Avviso($"Can't find anyone called @{handle}.");
        switch (mondo.Amicizia(handle))
        {
            case StatoAmicizia.Amico: throw new Avviso("You're already friends.");
            case StatoAmicizia.RichiestaInviata: throw new Avviso("You already asked. Wait for the reply.");
            case StatoAmicizia.RichiestaRicevuta:
                // chi chiede a chi aveva già chiesto: amici subito
                mondo.Ricevute.Remove(handle);
                mondo.Amici.Add(handle);
                break;
            default: mondo.Inviate.Add(handle); break;
        }
        return Task.CompletedTask;
    }

    public Task Rispondi(string id, bool accetta)
    {
        if (mondo.Ricevute.Remove(id) && accetta) mondo.Amici.Add(id);
        return Task.CompletedTask;
    }

    public Task Annulla(string id) { mondo.Inviate.Remove(id); return Task.CompletedTask; }

    public Task RimuoviAmico(string id) { mondo.Amici.Remove(id); return Task.CompletedTask; }

    public Task<IReadOnlyList<Persona>> CercaPersone(string testo)
    {
        var cercato = testo.Trim('@', ' ').ToLowerInvariant();
        if (cercato.Length == 0) return Task.FromResult<IReadOnlyList<Persona>>([]);
        return Task.FromResult<IReadOnlyList<Persona>>(mondo.Persone.Where(p => p.Handle.Contains(cercato) || p.Nome.ToLowerInvariant().StartsWith(cercato))
            .Select(p => mondo.PersonaDi(p.Handle)).OfType<Persona>().ToList());
    }

    public Task<Profilo> Profilo(string? handle) =>
        handle is null || handle == mondo.Io.Handle ? mondo.MioProfilo() : mondo.ProfiloDi(handle);

    public async Task<Profilo> Salva(ModificaProfilo modifica)
    {
        var profilo = await mondo.MioProfilo();
        var nome = modifica.Nome.Trim();
        if (nome.Length is < 1 or > 32) throw new Avviso("The name must be 1 to 32 characters.");
        if (modifica.Bio.Length > 190) throw new Avviso("The bio can be up to 190 characters.");
        if (modifica.Handle != profilo.Handle)
        {
            if (RegoleHandle.Difetto(modifica.Handle) is { } difetto) throw new Avviso(difetto + ".");
            if (mondo.Conto is { } conto && (await conto.HandleLibero(modifica.Handle)).Tipo != EsitoHandleTipo.Libero)
                throw new Avviso($"@{modifica.Handle} is already taken.");
        }
        if (modifica.Legami.Count > 6 || modifica.Legami.Any(l => l.Url.Scheme != "https")) throw new Avviso("Up to six links, each starting with https.");
        var discord = modifica.Discord.Trim();
        var nuovo = profilo with
        {
            Nome = nome, Handle = modifica.Handle, Bio = modifica.Bio, Pronomi = modifica.Pronomi, Luogo = modifica.Luogo, Accento = modifica.Accento,
            Sfumatura = modifica.Sfumatura, Verso = modifica.Verso,
            // in memoria il file scelto fa da immagine: il server vero lo riceve e rimanda il suo indirizzo
            Foto = modifica.TogliFoto ? null : modifica.NuovaFoto ?? profilo.Foto,
            Banner = modifica.TogliBanner ? null : modifica.NuovoBanner ?? profilo.Banner,
            Sfondo = modifica.TogliSfondo ? null : modifica.NuovoSfondo ?? profilo.Sfondo,
            SchedaOpacita = Math.Clamp(modifica.SchedaOpacita, 0.2, 1), SchedaSfocatura = Math.Clamp(modifica.SchedaSfocatura, 0, 30),
            Effetto = modifica.Effetto, Carattere = modifica.Carattere, AnelloFoto = modifica.Anello, Inni = modifica.Inni.Take(3).ToList(),
            Vetrina = modifica.Vetrina.Take(6).ToList(), Legami = modifica.Legami, Discord = discord.Length == 0 ? null : discord,
            Badge = modifica.BadgeInVista.Take(6).ToList(),
        };
        mondo.ImpostaMio(nuovo);
        if (mondo.Conto?.Account is { } a) mondo.Conto.Account = a with { Handle = nuovo.Handle, Nome = nuovo.Nome };
        return nuovo;
    }

    public Task<Riservatezza> Riservatezza() => Task.FromResult(mondo.Riservatezza);

    public Task SalvaRiservatezza(Riservatezza riservatezza) { mondo.Riservatezza = riservatezza; return Task.CompletedTask; }

    public Task<Stagione> Classifica(string? stagione, bool soloAmici) => Task.FromResult(mondo.Classifica(stagione, soloAmici));

    public Task<IReadOnlyList<string>> StagioniPassate() => Task.FromResult<IReadOnlyList<string>>([MondoProva.StagioneDi(1), MondoProva.StagioneDi(2)]);
}

// MARK: - Account

public sealed class ProvaAccount : Osservabile, IServizioAccount
{
    Account? account = new() { Id = "io", Email = "carpa@example.com", Handle = "carpa", Nome = "carpa" };
    Account? inAttesa;
    readonly MondoProva mondo;
    static readonly HashSet<string> Riservati = ["admin", "support", "official", "staff", "system", "aiuto", "profilo", "classifica",
                                                 "amici", "impostazioni", global::App.Marchio.Nome.ToLowerInvariant()];

    public ProvaAccount(MondoProva mondo) { this.mondo = mondo; mondo.Conto = this; }

    public Account? Account { get => account; set => Imposta(ref account, value); }

    static Account Carpa => new() { Id = "io", Email = "carpa@example.com", Handle = "carpa", Nome = "carpa" };

    public async Task Registra(string email, string password, string handle, string nome)
    {
        await Task.Delay(350);
        if (!SembraEmail(email)) throw new Avviso("This email doesn't look right.");
        if (password.Length < 8) throw new Avviso("The password needs at least 8 characters.");
        if (email.Equals("carpa@example.com", StringComparison.OrdinalIgnoreCase)) throw new Avviso("There's already an account with this email. Try signing in.");
        var esito = await HandleLibero(handle);
        switch (esito.Tipo)
        {
            case EsitoHandleTipo.Occupato: throw new Avviso($"@{handle} is already taken.");
            case EsitoHandleTipo.Riservato: throw new Avviso($"@{handle} can't be used.");
            case EsitoHandleTipo.NonValido: throw new Avviso(esito.Difetto + ".");
        }
        var mostrato = nome.Trim();
        inAttesa = new Account { Id = "nuovo", Email = email, Handle = handle, Nome = mostrato.Length == 0 ? handle : mostrato };
    }

    public async Task Verifica(string email, string codice)
    {
        await Task.Delay(350);
        if (codice != "123456") throw new Avviso("That code isn't right. Check the email and try again.");
        Account = inAttesa ?? new Account { Id = "nuovo", Email = email, Handle = "new", Nome = "New" };
        inAttesa = null;
    }

    public Task RimandaCodice(string email) => Task.Delay(350);

    public async Task Entra(string login, string password)
    {
        await Task.Delay(350);
        var chi = login.Trim('@', ' ').ToLowerInvariant();
        if (chi.Length == 0 || password.Length == 0) throw new Avviso("Enter your email and password.");
        if (chi is not ("carpa" or "carpa@example.com") || password.Length < 8) throw new Avviso("Wrong email or password.");
        Account = Carpa;
    }

    public async Task EntraConDiscord(CancellationToken annulla = default) { await Task.Delay(600, annulla); Account = Carpa; }

    public async Task EntraConGoogle(CancellationToken annulla = default) { await Task.Delay(600, annulla); Account = Carpa; }

    public async Task Collega(AccountEsterno esterno, CancellationToken annulla = default)
    {
        await Task.Delay(400, annulla);
        if (Account is { } a) Account = esterno == AccountEsterno.Google ? a with { Google = true } : a with { Discord = "carpa" };
    }

    public async Task Scollega(AccountEsterno esterno)
    {
        await Task.Delay(250);
        if (Account is { } a) Account = esterno == AccountEsterno.Google ? a with { Google = false } : a with { Discord = null };
    }

    public async Task ScegliHandle(string handle)
    {
        await Task.Delay(300);
        if (Account is { } a) Account = a with { Handle = handle, ScegliHandle = false };
    }

    public Task Esci() { Account = null; return Task.CompletedTask; }

    public async Task Elimina(string? password = null) { await Task.Delay(350); Account = null; }

    public async Task<EsitoHandle> HandleLibero(string handle)
    {
        await Task.Delay(250);
        if (RegoleHandle.Difetto(handle) is { } difetto) return new EsitoHandle(EsitoHandleTipo.NonValido, difetto);
        if (handle == Account?.Handle) return new EsitoHandle(EsitoHandleTipo.Libero);
        if (Riservati.Contains(handle)) return new EsitoHandle(EsitoHandleTipo.Riservato);
        if (handle == "carpa" || mondo.Persone.Any(p => p.Handle == handle)) return new EsitoHandle(EsitoHandleTipo.Occupato);
        return new EsitoHandle(EsitoHandleTipo.Libero);
    }

    public static bool SembraEmail(string testo)
    {
        var parti = testo.Split('@');
        return parti.Length == 2 && parti[0].Length > 0 && parti[1].Contains('.') && !parti[1].EndsWith('.') && !testo.Contains(' ');
    }
}

// MARK: - Jam

public sealed class ProvaJam(MondoProva mondo) : Osservabile, IServizioJam
{
    StatoJam? stato;
    public StatoJam? Stato { get => stato; set => Imposta(ref stato, value); }

    /// <summary>Sei caratteri senza quelli che si confondono (0 e O, 1 e I).</summary>
    public const string Alfabeto = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";

    public async Task Apri()
    {
        await Task.Delay(250);
        var codice = new string(Enumerable.Range(0, 6).Select(_ => Alfabeto[Random.Shared.Next(Alfabeto.Length)]).ToArray());
        Stato = new StatoJam { Codice = codice, Padrone = mondo.Io, Persone = [mondo.Io], SonoIlPadrone = true };
    }

    public async Task Entra(string scritto)
    {
        var codice = new string(scritto.ToUpperInvariant().Where(c => !char.IsWhiteSpace(c)).ToArray());
        if (codice.Length != 6) throw new Avviso("The code has six characters.");
        await Task.Delay(250);
        if (!codice.All(Alfabeto.Contains) || codice.Distinct().Count() <= 1) throw new Avviso("Can't find a jam with this code.");
        await Riempi(mia: false, codice);
    }

    public Task Esci() { Stato = null; return Task.CompletedTask; }

    public Task Aggiungi(IReadOnlyList<Track> brani)
    {
        if (Stato is not { } jam) return Task.CompletedTask;
        if (!jam.SonoIlPadrone && !jam.OspitiAggiungono) throw new Avviso("In this jam, only the host picks the songs.");
        var coda = jam.Coda.Concat(brani.Select(b => new VoceRaccolta(Guid.NewGuid().ToString(), b, mondo.Io, DateTimeOffset.Now))).ToList();
        Stato = jam with { Coda = coda, Corrente = jam.Corrente ?? coda.FirstOrDefault()?.Brano };
        return Task.CompletedTask;
    }

    public Task Togli(string voce)
    {
        if (Stato is { } jam) Stato = jam with { Coda = jam.Coda.Where(v => v.Id != voce).ToList() };
        return Task.CompletedTask;
    }

    public Task Imposta(bool ospitiAggiungono, bool ospitiControllano)
    {
        if (Stato is { SonoIlPadrone: true } jam) Stato = jam with { OspitiAggiungono = ospitiAggiungono, OspitiControllano = ospitiControllano };
        return Task.CompletedTask;
    }

    public Task Invita(IReadOnlyList<string> persone)
    {
        if (Stato is not { } jam) throw new Avviso("Start a jam first.");
        Stato = jam with { Invitati = jam.Invitati.Union(persone).ToHashSet() };
        return Task.CompletedTask;
    }

    public Task ImpostaSoloAmici(bool soloAmici)
    {
        if (Stato is { SonoIlPadrone: true } jam) Stato = jam with { SoloAmiciAggiungono = soloAmici };
        return Task.CompletedTask;
    }

    /// <summary>Una jam già avviata, con gente e coda: mia o di un'amica.</summary>
    public async Task Riempi(bool mia, string codice = "K7RM2X")
    {
        var brani = (await mondo.MaterialeDiProva()).Brani;
        var ospiti = mondo.Amici.Take(3).Select(mondo.PersonaDi).OfType<Persona>().ToList();
        if (ospiti.Count == 0) return;
        var amica = ospiti[0];
        var gente = mia ? new[] { mondo.Io }.Concat(ospiti).ToList() : new[] { amica, mondo.Io }.Concat(ospiti.Skip(1)).ToList();
        var coda = brani.Skip(5).Take(5).Select((b, posto) => new VoceRaccolta($"jam{posto}", b, gente[posto % gente.Count], DateTimeOffset.Now)).ToList();
        Stato = new StatoJam
        {
            Codice = codice, Padrone = mia ? mondo.Io : amica, Persone = gente, Coda = coda, Corrente = coda.FirstOrDefault()?.Brano,
            SonoIlPadrone = mia,
        };
    }
}

// MARK: - Impostazioni

public sealed class ProvaImpostazioni(MondoProva mondo) : IServizioImpostazioni
{
    readonly List<VoceSorgente> voci =
    [
        new() { Id = "local", Nome = "Files on this PC", Spiegazione = "The music already on your computer.", Accesa = true },
        new() { Id = "subsonic", Nome = "Personal server", Spiegazione = "Your own OpenSubsonic-compatible server, like Navidrome.", ChiedeAccesso = true },
        new() { Id = "audius", Nome = "Audius", Spiegazione = "An open catalog of independent artists.", Accesa = true },
        new() { Id = "archive", Nome = "Internet Archive", Spiegazione = "Recorded concerts and public domain records.", Accesa = true },
        new() { Id = "web", Nome = "Web player", Spiegazione = "The official YouTube Music web player, controlled by the app.", Accesa = true,
                ChiedeAccesso = true, BloccaPubblicita = true },
        new() { Id = "preview", Nome = "Previews", Spiegazione = "Thirty seconds from the catalog, when nothing else has the song.", Accesa = true },
    ];

    public Task<IReadOnlyList<VoceSorgente>> Sorgenti() => Task.FromResult<IReadOnlyList<VoceSorgente>>(voci.ToList());

    public Task ImpostaSorgente(string id, bool accesa) => Cambia(id, v => v with { Accesa = accesa });

    public Task OrdinaSorgenti(IReadOnlyList<string> ids)
    {
        int Posto(string id) { var i = ids.ToList().IndexOf(id); return i < 0 ? int.MaxValue : i; }
        var ordinate = voci.OrderBy(v => Posto(v.Id)).ToList();
        voci.Clear();
        voci.AddRange(ordinate);
        return Task.CompletedTask;
    }

    public Task ImpostaBloccaPubblicita(string id, bool blocca) => Cambia(id, v => v.BloccaPubblicita is null ? v : v with { BloccaPubblicita = blocca });

    public Task ImpostaAccessoFatto(string id, bool fatto) => Cambia(id, v => v with { AccessoFatto = fatto });

    Task Cambia(string id, Func<VoceSorgente, VoceSorgente> modifica)
    {
        var posto = voci.FindIndex(v => v.Id == id);
        if (posto >= 0) voci[posto] = modifica(voci[posto]);
        return Task.CompletedTask;
    }

    // MARK: Importazione

    List<EsitoImportazione.Incerto> incerti = [];
    /// <summary>L'ultima anteprima finta: da file un archivio intero, da link una playlist sola.</summary>
    AnteprimaImportazione? anteprima;
    readonly HashSet<ServizioMusica> collegati = [];
    bool YoutubeCollegato => collegati.Contains(ServizioMusica.Youtube);
    /// <summary>Come <c>PROVA_IMPORTA_TUTTO=1</c> del Mac: anche dal link finto arriva l'archivio intero.</summary>
    public bool ImportaTutto { get; set; }

    static bool HaHttps(string indirizzo) => Uri.TryCreate(indirizzo, UriKind.Absolute, out var u) && u.Scheme == "https";

    public async Task<EsitoImportazione> Importa(IReadOnlyList<Uri> file, string? link, Action<double, string> avanzamento, CancellationToken annulla = default)
    {
        var indirizzo = (link ?? "").Trim();
        if (file.Count == 0 && indirizzo.Length == 0) throw new Avviso("Choose a file or paste a link.");
        if (file.Count == 0 && !HaHttps(indirizzo)) throw new Avviso("The link must start with https://");
        var brani = (await mondo.MaterialeDiProva()).Brani;
        avanzamento(0, file.Count == 0 ? "Opening the playlist page" : "Reading the files");
        await Task.Delay(500, annulla);
        await Passi(brani, avanzamento, annulla);
        List<EsitoImportazione.Lista> liste = file.Count == 0
            ? [new("link", "Playlist from the link", 46, 2, 1)]
            : [new("preferiti", "Liked songs", 412, 2, 6), new("notti", "notti in tangenziale", 58, 1, 0), new("corsa", "da corsa", 33, 0, 2)];
        List<Track> Candidati(int da) => brani.Skip(da).Take(3).ToList();
        incerti =
        [
            new("i1", liste[0].Nome, "Luce bassa (versione 2019), Orchestra di prova", Candidati(3)),
            new("i2", liste[0].Nome, "Tangenziale est, dal vivo", Candidati(8)),
        ];
        if (liste.Count > 1) incerti.Add(new("i3", liste[1].Nome, "Nastro due, lato B", Candidati(12)));
        return new EsitoImportazione(liste, [], incerti.ToList());
    }

    public Task Risolvi(string id, Track? brano) { incerti.RemoveAll(i => i.Id == id); return Task.CompletedTask; }

    public async Task<AnteprimaImportazione> AnteprimaImportazione(IReadOnlyList<Uri> file, string? link, CancellationToken annulla = default)
    {
        var indirizzo = (link ?? "").Trim();
        if (file.Count == 0 && indirizzo.Length == 0 && collegati.Count == 0) throw new Avviso("Connect an account, choose a file or paste a link.");
        if (file.Count == 0 && indirizzo.Length > 0 && !HaHttps(indirizzo)) throw new Avviso("The link must start with https://");
        var figure = (await mondo.MaterialeDiProva()).Brani.Select(b => b.Artwork).OfType<Uri>().ToList();
        Uri? Figura(int posto) => figure.Count == 0 ? null : figure[posto % figure.Count];
        await Task.Delay(300, annulla);
        List<AnteprimaImportazione.Voce> voci;
        if (file.Count == 0 && collegati.Count == 0 && !ImportaTutto)
            voci = [new("link", Stato.AnteprimaImportazione.Tipo.Playlist, "Playlist from the link", 49, Figura(2))];
        else
            voci =
            [
                new("preferiti", Stato.AnteprimaImportazione.Tipo.Preferiti, "Liked songs", 420),
                new("notti", Stato.AnteprimaImportazione.Tipo.Playlist, "notti in tangenziale", 59, Figura(1)),
                new("corsa", Stato.AnteprimaImportazione.Tipo.Playlist, "da corsa", 35, Figura(4)),
                new("domenica", Stato.AnteprimaImportazione.Tipo.Playlist, "domenica mattina", 22, Figura(6)),
                new("cucina", Stato.AnteprimaImportazione.Tipo.Playlist, "Kitchen radio", 41),
                new("studio", Stato.AnteprimaImportazione.Tipo.Playlist, "focus, no words", 118, Figura(9)),
                new("estate", Stato.AnteprimaImportazione.Tipo.Playlist, "summer 2019", 64, Figura(11)),
                new("daily", Stato.AnteprimaImportazione.Tipo.Playlist, "Daily Mix 1", 50, Figura(13)),
                new("album", Stato.AnteprimaImportazione.Tipo.Album, "Saved albums", 24),
                new("artisti", Stato.AnteprimaImportazione.Tipo.Artisti, "Followed artists", 31),
            ];
        if (YoutubeCollegato || ImportaTutto)
            voci.AddRange([
                new("yt-piaciuti", Stato.AnteprimaImportazione.Tipo.Preferiti, "Liked music", 318),
                new("yt-viaggio", Stato.AnteprimaImportazione.Tipo.Playlist, "in treno", 27, Figura(15)),
                new("yt-live", Stato.AnteprimaImportazione.Tipo.Playlist, "live sessions", 12, Figura(17))]);
        if (collegati.Contains(ServizioMusica.Apple) || ImportaTutto)
            voci.AddRange([
                new("am-preferiti", Stato.AnteprimaImportazione.Tipo.Playlist, "Favorite Songs", 96, Figura(19)),
                new("am-auto", Stato.AnteprimaImportazione.Tipo.Playlist, "road trip", 44, Figura(21))]);
        anteprima = new AnteprimaImportazione(voci);
        return anteprima;
    }

    public async Task<EsitoImportazione> Importa(IReadOnlySet<string> scelte, Action<double, string> avanzamento, CancellationToken annulla = default)
    {
        if (anteprima is null) throw new Avviso("Read your files again, then choose what to import.");
        var scelti = anteprima.Sceglibili.Where(v => scelte.Contains(v.Id)).ToList();
        if (scelti.Count == 0) throw new Avviso("Choose at least one list to import.");
        var brani = (await mondo.MaterialeDiProva()).Brani;
        await Passi(brani, avanzamento, annulla);
        // circa un brano su cento resta incerto e qualcuno manca: come un'importazione vera
        var liste = scelti.Select(voce =>
        {
            var diBrani = voce.Tipo is Stato.AnteprimaImportazione.Tipo.Playlist or Stato.AnteprimaImportazione.Tipo.Preferiti;
            var incerti = diBrani ? (voce.Quanti >= 100 ? 2 : voce.Quanti >= 40 ? 1 : 0) : 0;
            var mancanti = voce.Quanti / 30;
            return new EsitoImportazione.Lista(voce.Id, voce.Nome, voce.Quanti - incerti - mancanti, incerti, mancanti, diBrani);
        }).ToList();
        var nuovi = new List<EsitoImportazione.Incerto>();
        foreach (var lista in liste)
            for (var numero = 0; numero < lista.Incerti; numero++)
                nuovi.Add(new($"{lista.Id}.{numero}", lista.Nome,
                    numero == 0 ? "Luce bassa (versione 2019), Orchestra di prova" : "Tangenziale est, dal vivo",
                    brani.Skip(3 + nuovi.Count * 4).Take(3).ToList()));
        incerti = nuovi;
        return new EsitoImportazione(liste, [], nuovi.ToList());
    }

    /// <summary>Ventidue passi finti, ognuno col nome di un brano, come una lettura vera.</summary>
    static async Task Passi(IReadOnlyList<Track> brani, Action<double, string> avanzamento, CancellationToken annulla)
    {
        const int passi = 22;
        for (var passo = 1; passo <= passi; passo++)
        {
            annulla.ThrowIfCancellationRequested();
            var brano = brani.Count == 0 ? null : brani[passo % brani.Count];
            avanzamento((double)passo / passi, brano is null ? "" : $"{brano.Title}, {brano.ArtistLine}");
            await Task.Delay(110, annulla);
        }
    }

    public async Task Collega(ServizioMusica musica, CancellationToken annulla = default)
    {
        await Task.Delay(600, annulla);
        collegati.Add(musica);
    }

    public Task Scollega(ServizioMusica musica) { collegati.Remove(musica); return Task.CompletedTask; }

    public bool Collegato(ServizioMusica musica) => collegati.Contains(musica);
}
