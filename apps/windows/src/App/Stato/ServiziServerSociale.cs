// Traduzione di apps/mac/Sources/App/Stato/ServiziServerSociale.swift. Amici, profili, riservatezza e classifica sul server.
using App.Design;
using PlayerCloud;
using PlayerModels;
using ProfiloApp = App.Stato.Profilo;
using RichiesteApp = App.Stato.Richieste;
using RiservatezzaApp = App.Stato.Riservatezza;

namespace App.Stato;

public sealed class ServerSociale(Server server) : IServizioSociale
{
    /// <summary>Quanto dura una sessione privata accesa dalle pagine: il server vuole un'ora di fine, le pagine un interruttore.</summary>
    public static readonly TimeSpan DurataSessionePrivata = TimeSpan.FromHours(6);

    ApiClient Client => server.Client;

    /// <summary>L'ultimo profilo privato letto: chi sono, la riservatezza com'è sul server, i legami com'erano.</summary>
    PrivateUser? io;
    /// <summary>L'ultimo quadro di amici e richieste: dice a ogni persona che amicizia c'è.</summary>
    FriendsOverview? quadro;

    public void Ricorda(PrivateUser user) => io = user;

    public void Dimentica()
    {
        io = null;
        quadro = null;
    }

    // MARK: Amicizie

    async Task<FriendsOverview> RileggiQuadro()
    {
        var letto = await AlServer.Fai(() => Client.FriendsAsync());
        quadro = letto;
        return letto;
    }

    StatoAmicizia Amicizia(string id)
    {
        if (id == io?.Id) return StatoAmicizia.Io;
        if (quadro is null) return StatoAmicizia.Nessuno;
        if (quadro.Friends.Any(f => f.Id == id)) return StatoAmicizia.Amico;
        if (quadro.Incoming.Any(r => r.User.Id == id)) return StatoAmicizia.RichiestaRicevuta;
        if (quadro.Outgoing.Any(r => r.User.Id == id)) return StatoAmicizia.RichiestaInviata;
        return StatoAmicizia.Nessuno;
    }

    Persona PersonaDa(CompactUser utente) => Converti.Persona(utente, Amicizia(utente.Id), Client);

    public async Task<IReadOnlyList<AmicoInAscolto>> AmiciInAscolto() =>
        AmiciInAscolto(await AlServer.Fai(() => Client.FriendsActivityAsync()));

    /// <summary>Gli amici in ascolto da voci già arrivate (per esempio col controllo periodico, <see cref="Server.ControlloPeriodico"/>).</summary>
    public IReadOnlyList<AmicoInAscolto> AmiciInAscolto(IEnumerable<ActivityEntry> voci) => voci.Select(voce =>
    {
        var p = Converti.Persona(voce.User, StatoAmicizia.Amico, Client);
        return new AmicoInAscolto(p.Id, p.Nome, p.Handle, p.Foto, p.Colore, voce.Track, voce.Playing) { Vivo = Converti.Vivo(voce) };
    }).ToList();

    public async Task<IReadOnlyList<Persona>> Amici() =>
        (await RileggiQuadro()).Friends.Select(f => Converti.Persona(f.User, StatoAmicizia.Amico, Client)).ToList();

    public async Task<IReadOnlyList<RichiestaAmicizia>> Richieste()
    {
        var letto = await RileggiQuadro();
        return letto.Incoming.Select(r => new RichiestaAmicizia(r.Id, Converti.Persona(r.User, StatoAmicizia.RichiestaRicevuta, Client), true))
            .Concat(letto.Outgoing.Select(r => new RichiestaAmicizia(r.Id, Converti.Persona(r.User, StatoAmicizia.RichiestaInviata, Client), false)))
            .ToList();
    }

    public async Task ChiediAmicizia(string scritto)
    {
        var handle = HandleRules.Normalize(scritto);
        if (handle.Length == 0) throw new Avviso("Enter the name of the person you want to add.");
        if (handle == io?.Handle) throw new Avviso("That's you.");
        await AlServer.Fai(() => Client.RequestFriendAsync(handle), handle);
        quadro = null;
    }

    /// <summary><paramref name="id"/> è quello della richiesta (dalla pagina Amici) o quello della persona (dal suo profilo).</summary>
    async Task<string> Richiesta(string id, bool ricevuta)
    {
        string? Cerca(FriendsOverview q) => (ricevuta ? q.Incoming : q.Outgoing).FirstOrDefault(r => r.Id == id || r.User.Id == id)?.Id;
        if (quadro is not null && Cerca(quadro) is { } trovata) return trovata;
        return Cerca(await RileggiQuadro()) ?? throw new Avviso("This request isn't there anymore.");
    }

    public async Task Rispondi(string id, bool accetta)
    {
        var vera = await Richiesta(id, ricevuta: true);
        if (accetta) await AlServer.Fai(() => Client.AcceptFriendRequestAsync(vera));
        else await AlServer.Fai(() => Client.DeclineFriendRequestAsync(vera));
        quadro = null;
    }

    public async Task Annulla(string id)
    {
        var vera = await Richiesta(id, ricevuta: false);
        await AlServer.Fai(() => Client.WithdrawFriendRequestAsync(vera));
        quadro = null;
    }

    public async Task RimuoviAmico(string id)
    {
        await AlServer.Fai(() => Client.RemoveFriendAsync(id));
        quadro = null;
    }

    public async Task<IReadOnlyList<Persona>> CercaPersone(string testo)
    {
        var cercato = testo.Trim('@', ' ');
        if (Converti.Caratteri(cercato) < 2) return [];
        if (quadro is null)
        {
            try { await RileggiQuadro(); } catch (Exception) { }
        }
        return (await AlServer.Fai(() => Client.SearchUsersAsync(cercato))).Select(PersonaDa).ToList();
    }

    // MARK: Profili

    public async Task<ProfiloApp> Profilo(string? handle)
    {
        if (handle is not null && HandleRules.Normalize(handle) != io?.Handle) return await Altro(HandleRules.Normalize(handle));
        return await Mio();
    }

    static async Task<T?> Forse<T>(Func<Task<T>> lavoro) where T : class
    {
        try { return await lavoro(); }
        catch (Exception) { return null; }
    }

    async Task<ProfiloApp> Mio()
    {
        var client = Client;
        var me = await AlServer.Fai(() => client.MeAsync());
        io = me.User;
        var handle = me.User.Handle;
        var numeri = Forse(() => client.MyStatsAsync());
        var liste = Forse(() => Pagination.CollectAsync(c => client.UserPlaylistsAsync(handle, c), maxItems: 30));
        var profilo = Base(me.User) with
        {
            Amicizia = StatoAmicizia.Io,
            Amici = me.Counts.Friends,
            // con «Show profile views» spento il numero sparisce anche dal mio profilo (il server me lo manda comunque)
            Visite = me.User.Privacy.ShowViews ? me.User.Views : null,
            Discord = me.User.Privacy.ShowDiscord ? me.User.Discord?.Username : null,
            // la scheda dell'ascolto sul mio profilo compare solo se gli amici lo vedrebbero: condivisione accesa e niente sessione privata
            Vivo = new Vivo
            {
                Nota = Converti.Nota(me.User.Note),
                Condivide = me.User.Privacy.ShareListening != ShareListening.Off
                            && (me.User.Privacy.PrivateUntil?.Date ?? DateTimeOffset.MinValue) <= DateTimeOffset.UtcNow,
            },
        };
        if (await numeri is { } n)
        {
            profilo = profilo with
            {
                OreStagione = n.Season.Seconds / 3600,
                PostoStagione = n.Season.Rank,
                GiorniDiFila = n.StreakDays,
                Avanzamento = new ProfiloApp.Progressi(n.TotalSeconds / 60, n.StreakDays, n.TopPlaylistFollowers, n.RoomsHosted),
            };
        }
        return profilo with { Playlist = Schede(await liste ?? []) };
    }

    async Task<ProfiloApp> Altro(string handle)
    {
        var client = Client;
        var utente = await AlServer.Fai(() => client.UserAsync(handle), handle);
        var numeri = Forse(() => client.UserStatsAsync(handle));
        var liste = Forse(() => Pagination.CollectAsync(c => client.UserPlaylistsAsync(handle, c), maxItems: 30));
        var tavola = Forse(() => client.LeaderboardAsync(limit: 100));
        var amicizia = utente.Relation == Relation.Me ? StatoAmicizia.Io
            : utente.Relation == Relation.Friend ? StatoAmicizia.Amico
            : utente.Relation == Relation.RequestSent ? StatoAmicizia.RichiestaInviata
            : utente.Relation == Relation.RequestReceived ? StatoAmicizia.RichiestaRicevuta
            : StatoAmicizia.Nessuno;
        var profilo = Base(utente) with { Amicizia = amicizia, Visite = utente.Views, Discord = utente.Discord?.Username, GiorniNoti = false };
        if (await numeri is { } n) profilo = profilo with { PostoStagione = n.Season.Rank };
        // le ore del mese non sono nei numeri pubblici: si leggono dalla classifica, se ci sta
        if ((await tavola)?.Entries.FirstOrDefault(e => e.User.Id == utente.Id) is { } voce) profilo = profilo with { OreStagione = voce.Seconds / 3600 };
        // cosa ascolta e la stanza che ospita arrivano col profilo stesso (solo per un amico che condivide): niente richieste in più
        var vivo = Converti.Vivo(utente.Note, utente.NowPlaying, utente.Jam);
        if (utente.NowPlaying is null && utente.Relation == Relation.Friend)
        {
            // un server di prima non manda `now_playing` col profilo: allora si guarda l'attività degli amici, come prima
            var ascolti = await Forse(() => client.FriendsActivityAsync());
            if (ascolti?.FirstOrDefault(a => a.User.Id == utente.Id) is { } suo) vivo = vivo with { Ascolto = Converti.Ascolto(suo.NowPlaying) };
        }
        profilo = profilo with { Vivo = vivo, Ascolta = vivo.Ascolto?.Brano, Suona = vivo.Ascolto?.Suona ?? false, PuoiAscoltare = utente.CanListenAlong };
        return profilo with { Playlist = Schede(await liste ?? []) };
    }

    /// <summary>Quello che il profilo ha uguale per me e per gli altri.</summary>
    ProfiloApp Base(UserProfile u)
    {
        var posseduti = u.Badges.Select(Converti.Badge).ToList();
        // in vista quelli scelti, nell'ordine scelto; se non ne ha scelto nessuno, i primi del catalogo
        var scelti = u.FeaturedBadges
            .Select(voluto => posseduti.FirstOrDefault(b => b.Id == voluto.Id.RawValue && (voluto.Season is null || b.Stagione == voluto.Season)))
            .OfType<Badge>().ToList();
        var profilo = new ProfiloApp
        {
            Nome = u.DisplayName, Handle = u.Handle, Bio = u.Bio, Foto = Converti.Media(u.Avatar, Client), Banner = Converti.Media(u.Banner, Client),
            Sfumatura = (u.Theme?.Colors ?? (IReadOnlyList<string>)[]).Select(Converti.Colore).OfType<uint>().ToList(),
            Verso = u.Theme?.Angle ?? 135,
            Badge = (scelti.Count == 0 ? posseduti : scelti).Take(6).ToList(),
            Vetrina = u.Showcase.Select(Converti.Album).OfType<Album>().ToList(),
            Amici = 0, OreStagione = 0, PostoStagione = null, GiorniDiFila = 0,
            Id = u.Id,
            BadgeOttenuti = posseduti,
            Accento = Converti.Colore(u.Accent),
            Sfondo = Converti.Media(u.Background, Client),
            SchedaOpacita = u.Card?.Opacity ?? 1,
            SchedaSfocatura = u.Card?.Blur ?? 0,
            Effetto = Converti.Effetto(u.NameEffect),
            Carattere = Converti.Carattere(u.Theme?.Font),
            Inni = u.Anthems.Take(3).ToList(),
            Luogo = u.Location,
            Pronomi = u.Pronouns,
            Legami = u.Links.Select(link => Uri.TryCreate(link.Url, UriKind.Absolute, out var url)
                    ? new ProfiloApp.Legame(Converti.TipoApp(link.Kind, url), url, string.IsNullOrEmpty(link.Label) ? null : link.Label)
                    : null)
                .OfType<ProfiloApp.Legame>().ToList(),
        };
        // l'anello con l'alone di prima diventa una linea semplice
        if (u.AvatarRing is { } anello && anello.Style != RingStyle.None)
            profilo = profilo with { AnelloFoto = new ProfiloApp.Anello(Converti.Colore(anello.Color) ?? profilo.Tinta(), anello.Style == RingStyle.Double) };
        return profilo;
    }

    IReadOnlyList<ProfiloApp.Lista> Schede(IEnumerable<PlayerCloud.Playlist> elenco) =>
        elenco.Select(lista => new ProfiloApp.Lista(lista.Id, lista.Name, Converti.Media(lista.Cover, Client) ?? server.Libreria.Figura(lista.Id))).ToList();

    public async Task<ProfiloApp> Salva(ModificaProfilo modifica)
    {
        var client = Client;
        io ??= (await AlServer.Fai(() => client.MeAsync())).User;
        if (io is not { } mio) throw new Avviso("You were signed out. Sign in again.");
        var nome = modifica.Nome.Trim();
        if (Converti.Caratteri(nome) is < 1 or > 32) throw new Avviso("The name must be 1 to 32 characters.");
        if (Converti.Caratteri(modifica.Bio) > 190) throw new Avviso("The bio can be up to 190 characters.");
        if (modifica.Legami.Count > 6 || !modifica.Legami.All(l => l.Url.Scheme == "https" && l.Url.AbsoluteUri.Length <= 200))
            throw new Avviso("Up to six links, each starting with https.");
        var discord = modifica.Discord.Trim();
        if (discord.Length > 0 && mio.Discord is null) throw new Avviso("Your Discord name comes from your Discord account, which isn't connected yet.");

        var patch = new ProfilePatch
        {
            DisplayName = nome,
            Bio = modifica.Bio,
            Pronouns = Converti.Prefisso(modifica.Pronomi, 40),
            Location = Converti.Prefisso(modifica.Luogo, 40),
            Handle = modifica.Handle != mio.Handle ? modifica.Handle : null,
            Accent = Field<string>.Set(Converti.Hex(modifica.Accento)),
            Theme = modifica.Sfumatura.Count == 0
                ? Field<ProfileTheme>.Clear
                : Field<ProfileTheme>.Set(new ProfileTheme(modifica.Sfumatura.Take(3).Select(Converti.Hex).ToValueList(),
                    Math.Min(360, Math.Max(0, (int)Math.Round(modifica.Verso, MidpointRounding.AwayFromZero))),
                    modifica.Carattere == ProfiloApp.CarattereNome.Jakarta ? null : Converti.NomeCarattere(modifica.Carattere))),
            Card = Field<ProfileCard>.Set(new ProfileCard(Math.Min(1, Math.Max(0.2, modifica.SchedaOpacita)),
                Math.Min(40, Math.Max(0, Math.Round(modifica.SchedaSfocatura, MidpointRounding.AwayFromZero))))),
            NameEffect = Converti.Effetto(modifica.Effetto),
            AvatarRing = modifica.Anello is { } a
                ? Field<AvatarRing>.Set(new AvatarRing(Converti.Hex(a.Colore), a.Doppio ? RingStyle.Double : RingStyle.Solid))
                : Field<AvatarRing>.Clear,
            // le canzoni vanno tutte insieme: l'elenco sostituisce quello di prima, vuoto le toglie
            Anthems = modifica.Inni.Take(3).ToValueList(),
            Showcase = modifica.Vetrina.Take(6).Select(Converti.Vetrina).ToValueList(),
            // un legame che non è cambiato tiene il tipo preciso che aveva sul server
            Links = modifica.Legami.Select(legame =>
            {
                var prima = mio.Links.FirstOrDefault(l => l.Url == legame.Url.AbsoluteUri);
                return new ProfileLink(prima?.Kind ?? Converti.TipoServer(legame), legame.Url.AbsoluteUri, legame.Etichetta ?? prima?.Label);
            }).ToValueList(),
            FeaturedBadges = modifica.BadgeInVista.Take(6).Select(b => new FeaturedBadge(BadgeId.Create(b.Id), b.Stagione)).ToValueList(),
            Privacy = mio.Discord is not null && mio.Privacy.ShowDiscord != (discord.Length > 0) ? new PrivacyPatch { ShowDiscord = discord.Length > 0 } : null,
        };
        var salvato = await AlServer.Fai(() => client.UpdateProfileAsync(patch), modifica.Handle);
        io = salvato.User;

        // le immagini dopo il resto: il server lo accetta tutto o niente, le immagini una alla volta
        await Immagine(ProfileImageSlot.Avatar, modifica.NuovaFoto, modifica.TogliFoto);
        await Immagine(ProfileImageSlot.Banner, modifica.NuovoBanner, modifica.TogliBanner);
        await Immagine(ProfileImageSlot.Background, modifica.NuovoSfondo, modifica.TogliSfondo);
        if (server.Account.Account is { } account)
        {
            var nuovo = Converti.AccountDa(salvato.User);
            if (nuovo.Email.Length == 0) nuovo = nuovo with { Email = account.Email };
            server.Account.Account = nuovo;
        }
        return await Mio();
    }

    async Task Immagine(ProfileImageSlot posto, Uri? nuova, bool togli)
    {
        var client = Client;
        if (nuova is not null)
        {
            var file = Converti.Immagine(nuova);
            if (file.Dati.Length > posto.MaxBytes())
                throw new Avviso(posto == ProfileImageSlot.Avatar ? "The photo can be up to 4 MB." : "This image can be up to 8 MB.");
            await AlServer.Fai(() => client.UploadProfileImageAsync(posto, file.Dati, file.Tipo));
        }
        else if (togli)
        {
            await AlServer.Fai(() => client.DeleteProfileImageAsync(posto));
        }
    }

    // MARK: Riservatezza

    public async Task<RiservatezzaApp> Riservatezza()
    {
        var user = (await AlServer.Fai(() => Client.MeAsync())).User;
        io = user;
        return DaPrivacy(user.Privacy);
    }

    public static RiservatezzaApp DaPrivacy(PrivacySettings p) => new()
    {
        CondividiAscolto = p.ShareListening != ShareListening.Off,
        SessionePrivata = (p.PrivateUntil?.Date ?? DateTimeOffset.MinValue) > DateTimeOffset.UtcNow,
        InClassifica = p.Leaderboard,
        MostraVisite = p.ShowViews,
        Trovabile = p.Discoverable,
        Richieste = p.FriendRequests == FriendRequestPolicy.Nobody ? RichiesteApp.Nessuno
            : p.FriendRequests == FriendRequestPolicy.FriendsOfFriends ? RichiesteApp.AmiciDiAmici
            : RichiesteApp.Tutti,
        AscoltoInsieme = p.ListenAlong == ListenAlongPolicy.Everyone ? ChiAscolta.Tutti
            : p.ListenAlong == ListenAlongPolicy.FriendsFollowers ? ChiAscolta.AmiciEFollower
            : p.ListenAlong == ListenAlongPolicy.Off ? ChiAscolta.Nessuno
            : ChiAscolta.Amici,
        CondividiGusti = p.ShareTaste,
        GustiATutti = p.TasteAudience == TasteAudience.Everyone,
    };

    public static ListenAlongPolicy Politica(ChiAscolta chi) => chi switch
    {
        ChiAscolta.Tutti => ListenAlongPolicy.Everyone,
        ChiAscolta.AmiciEFollower => ListenAlongPolicy.FriendsFollowers,
        ChiAscolta.Nessuno => ListenAlongPolicy.Off,
        _ => ListenAlongPolicy.Friends,
    };

    public async Task SalvaRiservatezza(RiservatezzaApp riservatezza)
    {
        var client = Client;
        io ??= (await AlServer.Fai(() => client.MeAsync())).User;
        if (io is not { } mio) return;
        var ora = DaPrivacy(mio.Privacy);
        if (ora == riservatezza) return;
        var patch = new PrivacyPatch();
        if (ora.CondividiAscolto != riservatezza.CondividiAscolto)
            patch = patch with { ShareListening = riservatezza.CondividiAscolto ? ShareListening.Friends : ShareListening.Off };
        // si manda solo quando l'interruttore cambia: un salvataggio qualunque non deve allungarla
        if (ora.SessionePrivata != riservatezza.SessionePrivata)
            patch = patch with
            {
                PrivateUntil = riservatezza.SessionePrivata ? Field<DateTimeOffset>.Set(DateTimeOffset.UtcNow + DurataSessionePrivata) : Field<DateTimeOffset>.Clear,
            };
        if (ora.InClassifica != riservatezza.InClassifica) patch = patch with { Leaderboard = riservatezza.InClassifica };
        if (ora.MostraVisite != riservatezza.MostraVisite) patch = patch with { ShowViews = riservatezza.MostraVisite };
        if (ora.Trovabile != riservatezza.Trovabile) patch = patch with { Discoverable = riservatezza.Trovabile };
        if (ora.Richieste != riservatezza.Richieste)
            patch = patch with
            {
                FriendRequests = riservatezza.Richieste switch
                {
                    RichiesteApp.Tutti => FriendRequestPolicy.Everyone,
                    RichiesteApp.AmiciDiAmici => FriendRequestPolicy.FriendsOfFriends,
                    _ => FriendRequestPolicy.Nobody,
                },
            };
        if (ora.AscoltoInsieme != riservatezza.AscoltoInsieme) patch = patch with { ListenAlong = Politica(riservatezza.AscoltoInsieme) };
        if (ora.GustiATutti != riservatezza.GustiATutti)
            patch = patch with { TasteAudience = riservatezza.GustiATutti ? TasteAudience.Everyone : TasteAudience.Friends };
        io = (await AlServer.Fai(() => client.UpdateProfileAsync(new ProfilePatch { Privacy = patch }))).User;
    }

    // MARK: Ascoltare con qualcuno

    public async Task<SessioneAscolto?> Sessione(string handle)
    {
        var client = Client;
        ListeningSession letta;
        // il 404 non è un errore da mostrare: vuol dire «adesso non si può», e chi chiama smette o fa altro
        try { letta = await client.ListeningSessionAsync(handle); }
        catch (ApiError errore) when (errore.Kind == ApiErrorKind.NotFound) { return null; }
        catch (Exception errore) { throw Testi.Avviso(errore, handle); }
        return new SessioneAscolto(PersonaDa(letta.Host), letta.Track, letta.Playing, letta.PositionMs / 1000.0, letta.Listeners);
    }

    public async Task LasciaSessione(string handle)
    {
        var client = Client;
        await AlServer.Fai(() => client.LeaveListeningSessionAsync(handle));
    }

    // MARK: Classifica

    public async Task<Stagione> Classifica(string? stagione, bool soloAmici)
    {
        var client = Client;
        var tavola = await AlServer.Fai(() => client.LeaderboardAsync(stagione, soloAmici ? LeaderboardScope.Friends : LeaderboardScope.Global, 100));
        if (quadro is null)
        {
            try { await RileggiQuadro(); } catch (Exception) { }
        }
        if (io is null)
        {
            try { io = (await client.MeAsync()).User; } catch (Exception) { }
        }
        var voci = tavola.Entries.Select(e => new VoceClassifica(e.Rank, PersonaDa(e.User), e.Seconds, AspettoVoce(e.User, e.Look))).ToList();
        VoceClassifica? mia = null;
        if (tavola.Me is { } me)
        {
            // la mia voce fuori dai primi cento non ha l'aspetto: lo si legge dal mio profilo
            mia = voci.FirstOrDefault(v => v.Persona.Amicizia == StatoAmicizia.Io)
                  ?? (io is { } user ? new VoceClassifica(me.Rank, Converti.Persona(user.Compact, StatoAmicizia.Io, client), me.Seconds, AspettoMio(user)) : null);
        }
        return new Stagione(tavola.Season.Id, tavola.Season.EndsAt.Date, tavola.Season.Final, voci, mia);
    }

    /// <summary>
    /// La voce com'è sul profilo della persona: foto con l'anello, nome col suo carattere e il suo effetto, e per chi ha i
    /// bonus dei membri il banner e il bordo. Nulla da un server che non manda l'aspetto: la voce si disegna come prima.
    /// </summary>
    ProfiloApp? AspettoVoce(CompactUser utente, LeaderboardLook? look)
    {
        if (look is null) return null;
        var profilo = new ProfiloApp
        {
            Nome = utente.DisplayName, Handle = utente.Handle, Id = utente.Id, Foto = Converti.Media(utente.Avatar, Client),
            Accento = Converti.Colore(utente.Accent),
            Sfumatura = (look.Theme?.Colors ?? (IReadOnlyList<string>)[]).Select(Converti.Colore).OfType<uint>().ToList(),
            Verso = look.Theme?.Angle ?? 135,
            Effetto = Converti.Effetto(look.NameEffect),
            Carattere = Converti.Carattere(look.Theme?.Font),
            Membro = look.Member,
            // il server li toglie a chi non ha i bonus; qui si controlla di nuovo
            Banner = look.Member ? Converti.Media(look.Banner, Client) : null,
            Bordo = look.Member ? Piastra(look.Plate?.Style) : null,
        };
        // gli stili dei membri dell'anello (gold, shadow, neon) qui sono una linea semplice, come per chi non ha i bonus
        if (look.AvatarRing is { } anello && anello.Style != RingStyle.None)
            profilo = profilo with { AnelloFoto = new ProfiloApp.Anello(Converti.Colore(anello.Color) ?? profilo.Tinta(), anello.Style == RingStyle.Double) };
        return profilo;
    }

    /// <summary>L'aspetto della mia voce, dal mio profilo: il banner solo se ho i bonus (badge <c>member</c>, <c>founder</c> o
    /// <c>founder_friend</c>, cioè GOAT).</summary>
    ProfiloApp? AspettoMio(PrivateUser utente)
    {
        var membro = utente.Badges.Any(b => b.Id == BadgeId.Member || b.Id == BadgeId.Founder || b.Id == BadgeId.FounderFriend);
        return AspettoVoce(utente.Compact, new LeaderboardLook
        {
            AvatarRing = utente.AvatarRing, NameEffect = utente.NameEffect, Theme = utente.Theme, Banner = utente.Banner, Member = membro,
        });
    }

    /// <summary>Il nome del bordo come lo manda il server (un vecchio «dither» è «neon»); uno sconosciuto non si disegna.</summary>
    static string? Piastra(string? stile) => stile switch { "gold" => "gold", "shadow" => "shadow", "neon" or "dither" => "neon", _ => null };

    public async Task<IReadOnlyList<string>> StagioniPassate()
    {
        var client = Client;
        var chiuse = await AlServer.Fai(() => Pagination.CollectAsync(c => client.SeasonsAsync(c), maxItems: 24));
        return chiuse.Select(s => s.Id).ToList();
    }
}
