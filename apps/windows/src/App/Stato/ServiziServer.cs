// Traduzione di apps/mac/Sources/App/Stato/ServiziServer.swift. L'account sul server, e quello che serve a tutti i
// servizi del server: gli errori in parole semplici e il passaggio dai tipi del server a quelli delle pagine.
using System.Globalization;
using PlayerCloud;
using PlayerModels;
using ProfiloApp = App.Stato.Profilo;
using BadgeApp = App.Stato.Badge;

namespace App.Stato;

// MARK: - Errori

/// <summary>Password giusta, email mai confermata: la pagina d'accesso passa al codice (il server ne ha già mandato uno).</summary>
public sealed class EmailDaConfermare(string email) : Exception("Confirm your email first: enter the code we sent you.")
{
    public string Email { get; } = email;
}

/// <summary>Gli errori del server detti come li legge una persona. Ci si regola sul codice, mai sul testo del server.</summary>
public static class Testi
{
    public static string Errore(Exception errore, string? handle = null)
    {
        if (errore is Avviso avviso) return avviso.Testo;
        if (errore is EmailDaConfermare conferma) return conferma.Message;
        if (errore is DepositoNonScritto deposito) return deposito.Message;
        if (errore is not ApiError api) return "Something went wrong. Try again.";
        var nome = handle is null ? null : "@" + HandleRules.Normalize(handle);
        switch (api.Kind)
        {
            case ApiErrorKind.NetworkDown: return "Can't reach the server. Check your connection.";
            case ApiErrorKind.NotSignedIn or ApiErrorKind.Unauthorized: return "You were signed out. Sign in again.";
            case ApiErrorKind.InvalidResponse when (api.ResponseStatus ?? 0) >= 500: return "The server is busy right now. Try again in a moment.";
            case ApiErrorKind.InvalidResponse: return "The server sent something unexpected. Try again.";
            // il limite davanti al server (un import grande): passa in pochi secondi
            case ApiErrorKind.RateLimited when api.Code == "rate_limited": return "Too many requests at once. Wait a few seconds and try again.";
            case ApiErrorKind.RateLimited:
                if (api.Code == "too_many_attempts") return "Too many tries. Wait 15 minutes and try again.";
                if (api.Code == "handle_change_limit") return "You can change your @name twice every 14 days.";
                var attesa = api.RetryAfter ?? api.Failure?.RetryAfter;
                if (attesa is > 90) return $"Too many tries. Wait {(int)Math.Ceiling(attesa.Value / 60)} minutes and try again.";
                if (attesa is > 0) return $"Too many tries. Wait {(int)Math.Ceiling(attesa.Value)} seconds and try again.";
                return "Too many tries. Wait a minute and try again.";
        }
        switch (api.Code ?? "")
        {
            case "invalid_code": return "That code isn't right. Check the email and try again.";
            case "invalid_credentials": return "Wrong email, @name or password.";
            case "wrong_password": return "Wrong password.";
            case "invalid_handle": return RegoleHandle.Spiegazione;
            case "handle_reserved": return "This name can't be used.";
            case "handle_taken": return $"{nome ?? "This name"} is already taken.";
            case "email_taken": return "There's already an account with this email. Try signing in.";
            case "invalid_email": return "This email doesn't look right.";
            case "invalid_password" or "weak_password": return "The password needs at least 8 characters.";
            case "email_unavailable": return "The server can't send emails right now.";
            case "email_failed": return "The email couldn't be sent. Try again.";
            case "not_configured": return "Discord sign-in isn't set up yet.";
            case "invalid_ticket": return "The Discord sign-in expired. Try again.";
            case "discord_taken": return "This Discord account belongs to someone else.";
            case "last_sign_in_method": return "Set a password before disconnecting Discord.";
            case "requests_closed": return $"{nome ?? "This person"} isn't taking friend requests.";
            case "self_request": return "That's you.";
            case "already_friends": return "You're already friends.";
            case "friends_full" or "requests_full": return "You've reached the limit of friends and requests.";
            case "too_large": return "This image is too big. Photos and covers up to 4 MB, banners and backgrounds up to 8 MB.";
            case "invalid_image": return "This file isn't an image that works here. Use PNG, JPEG, WebP or GIF.";
            case "media_full": return "Your images are using all the space. Remove one and try again.";
            case "not_friends": return "You can only add friends.";
            case "playlist_full": return "This playlist is full.";
            case "playlists_full": return "You've reached the limit of playlists.";
            case "library_full": return "Your library is full.";
            case "not_public": return "Only public playlists can be followed.";
            case "own_playlist": return "This playlist is yours.";
            case "forbidden": return "You can't do that here.";
            case "not_found": return nome is null ? "This isn't here anymore." : $"Can't find anyone called {nome}.";
            default:
                var testo = api.Message.Trim();
                return testo.Length == 0 ? "Something went wrong. Try again." : testo;
        }
    }

    /// <summary>Lo stesso errore, pronto da lanciare alle pagine (che mostrano il testo dell'eccezione).</summary>
    public static Exception Avviso(Exception errore, string? handle = null)
    {
        if (errore is OperationCanceledException or EmailDaConfermare) return errore;
        return new Avviso(Errore(errore, handle));
    }
}

/// <summary>Fa una richiesta e, se va male, lancia l'errore già in parole semplici.</summary>
public static class AlServer
{
    public static async Task<T> Fai<T>(Func<Task<T>> lavoro, string? handle = null)
    {
        try { return await lavoro(); }
        catch (Exception errore) { throw Testi.Avviso(errore, handle); }
    }

    public static async Task Fai(Func<Task> lavoro, string? handle = null)
    {
        try { await lavoro(); }
        catch (Exception errore) { throw Testi.Avviso(errore, handle); }
    }
}

// MARK: - Dai tipi del server a quelli delle pagine

public static partial class Converti
{
    /// <summary>Le tinte per chi non ha scelto un accento: sempre la stessa per la stessa persona.</summary>
    static readonly uint[] Tinte = [0xFFB199, 0xB6D7A8, 0xA7C7FF, 0xE8C1FF, 0xF2C66D, 0xB7E0D2, 0xF4A9C0, 0xCDB8F0, 0xE6B58F, 0xBFD7EA];

    public static uint? Colore(string? hex)
    {
        var testo = hex?.Trim();
        if (string.IsNullOrEmpty(testo)) return null;
        if (testo.StartsWith('#')) testo = testo[1..];
        if (testo.Length != 6) return null;
        return uint.TryParse(testo, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var valore) ? valore : null;
    }

    public static string Hex(uint valore) => "#" + (valore & 0xFFFFFF).ToString("X6", CultureInfo.InvariantCulture);

    public static uint Tinta(string id)
    {
        // FNV-1a: uguale a ogni avvio, a differenza di GetHashCode
        uint impronta = 2_166_136_261;
        foreach (var b in System.Text.Encoding.UTF8.GetBytes(id)) impronta = unchecked((impronta ^ b) * 16_777_619);
        return Tinte[(int)(impronta % (uint)Tinte.Length)];
    }

    public static Uri? Media(MediaImage? immagine, ApiClient client) => immagine is null ? null : client.MediaUrl(immagine);

    public static Persona Persona(CompactUser utente, StatoAmicizia amicizia, ApiClient client) => new()
    {
        Id = utente.Id, Handle = utente.Handle, Nome = utente.DisplayName, Foto = Media(utente.Avatar, client),
        Colore = Colore(utente.Accent) ?? Tinta(utente.Id), Amicizia = amicizia,
    };

    public static BadgeApp Badge(PlayerCloud.Badge b) => new(b.Id.RawValue, b.Season, b.Rank, b.Tier, b.AwardedAt.Date);

    /// <summary>L'account come lo vede l'app, da quello che manda il server.</summary>
    public static Account AccountDa(PrivateUser user) => new()
    {
        Id = user.Id, Email = user.Email ?? "", Handle = user.Handle, Nome = user.DisplayName, ScegliHandle = user.NeedsHandleReview,
        Google = user.GoogleConnected, Discord = user.Discord?.Username, Password = user.HasPassword,
    };

    /// <summary>L'effetto del nome dal server. «glow» (l'alone di prima) non c'è più: diventa il nome semplice.</summary>
    public static ProfiloApp.EffettoNome Effetto(NameEffect e)
    {
        if (e == NameEffect.Tint) return ProfiloApp.EffettoNome.Tinta;
        if (e == NameEffect.Gradient) return ProfiloApp.EffettoNome.Sfumato;
        if (e == NameEffect.Wave) return ProfiloApp.EffettoNome.Onda;
        if (e == NameEffect.Shimmer) return ProfiloApp.EffettoNome.Luccichio;
        if (e == NameEffect.Typewriter) return ProfiloApp.EffettoNome.Macchina;
        if (e == NameEffect.Offset) return ProfiloApp.EffettoNome.Rilievo;
        return ProfiloApp.EffettoNome.Nessuno;
    }

    public static NameEffect Effetto(ProfiloApp.EffettoNome e) => e switch
    {
        ProfiloApp.EffettoNome.Tinta => NameEffect.Tint,
        ProfiloApp.EffettoNome.Sfumato => NameEffect.Gradient,
        ProfiloApp.EffettoNome.Onda => NameEffect.Wave,
        ProfiloApp.EffettoNome.Luccichio => NameEffect.Shimmer,
        ProfiloApp.EffettoNome.Macchina => NameEffect.Typewriter,
        ProfiloApp.EffettoNome.Rilievo => NameEffect.Offset,
        _ => NameEffect.None,
    };

    /// <summary>Il carattere del nome dal nome scritto dal server (<c>jakarta</c>, <c>grotesk</c>, <c>serif</c>, <c>wide</c>).</summary>
    public static ProfiloApp.CarattereNome Carattere(string? nome) =>
        nome is not null && Enum.TryParse<ProfiloApp.CarattereNome>(nome, ignoreCase: true, out var c) && Enum.IsDefined(c) && !char.IsDigit(nome[0])
            ? c : ProfiloApp.CarattereNome.Jakarta;

    public static string NomeCarattere(ProfiloApp.CarattereNome c) => c.ToString().ToLowerInvariant();

    // I legami: l'app ha tipi generici (sito, social, video, musica, codice, altro), il server tipi più precisi.
    // Verso il server si riconosce il sito dall'indirizzo; al ritorno il tipo preciso torna a quello generico.
    public static LinkKind TipoServer(ProfiloApp.Legame legame)
    {
        var host = legame.Url.Host.ToLowerInvariant();
        bool E(string dominio) => host == dominio || host.EndsWith("." + dominio, StringComparison.Ordinal);
        if (E("instagram.com")) return LinkKind.Instagram;
        if (E("tiktok.com")) return LinkKind.Tiktok;
        if (E("youtube.com") || E("youtu.be")) return LinkKind.Youtube;
        if (E("x.com") || E("twitter.com")) return LinkKind.X;
        if (E("twitch.tv")) return LinkKind.Twitch;
        if (E("discord.gg") || E("discord.com")) return LinkKind.Discord;
        if (E("github.com")) return LinkKind.Github;
        if (E("soundcloud.com")) return LinkKind.Soundcloud;
        if (E("spotify.com")) return LinkKind.Spotify;
        return legame.Tipo == "sito" ? LinkKind.Website : LinkKind.Other;
    }

    public static string TipoApp(LinkKind tipo, Uri url)
    {
        if (tipo == LinkKind.Website) return "sito";
        if (tipo == LinkKind.Instagram || tipo == LinkKind.X || tipo == LinkKind.Tiktok || tipo == LinkKind.Discord) return "social";
        if (tipo == LinkKind.Youtube || tipo == LinkKind.Twitch) return "video";
        if (tipo == LinkKind.Soundcloud || tipo == LinkKind.Spotify) return "musica";
        if (tipo == LinkKind.Github) return "codice";
        var host = url.Host.ToLowerInvariant();
        if (host.Contains("gitlab") || host.Contains("codeberg")) return "codice";
        if (host.Contains("bandcamp") || host.Contains("mixcloud")) return "musica";
        if (host.Contains("vimeo")) return "video";
        return "altro";
    }

    /// <summary>Un disco in vetrina: l'istantanea porta anche l'id del catalogo, così si riapre la sua pagina.</summary>
    public static ShowcaseEntry Vetrina(Album album)
    {
        var campi = new List<KeyValuePair<string, JsonValue>>
        {
            new("key", JsonValue.String(album.Id)), new("id", JsonValue.String(album.Id)), new("title", JsonValue.String(album.Title)),
            new("artists", JsonValue.Array(album.Artists.Select(artista =>
            {
                var voce = new List<KeyValuePair<string, JsonValue>> { new("name", JsonValue.String(artista.Name)) };
                if (artista.Id is { } id) voce.Add(new("id", JsonValue.String(id)));
                return JsonValue.Object(voce);
            }))),
        };
        if (album.Artwork is { } copertina) campi.Add(new("artwork", JsonValue.String(copertina.AbsoluteUri)));
        if (album.Year is int anno) campi.Add(new("year", JsonValue.Number(anno)));
        return new ShowcaseEntry(ShowcaseKind.Album, new ValueMap<JsonValue>(campi));
    }

    public static Album? Album(ShowcaseEntry voce)
    {
        var id = voce.Fields.TryGetValue("id", out var i) ? i.StringValue : null;
        if (voce.Kind != ShowcaseKind.Album || (voce.Key ?? id) is not { } chiave) return null;
        var artisti = (voce.Fields.TryGetValue("artists", out var a) ? a.ArrayValue : null)?
            .Select(x => x["name"]?.StringValue is { } nome ? new ArtistRef(nome, x["id"]?.StringValue) : null)
            .OfType<ArtistRef>().ToList() ?? [];
        var copertina = voce.Fields.TryGetValue("artwork", out var c) && c.StringValue is { } s && Uri.TryCreate(s, UriKind.Absolute, out var u) ? u : null;
        int? anno = voce.Fields.TryGetValue("year", out var y) && y.DoubleValue is double d ? (int)d : null;
        return new Album { Id = id ?? chiave, Title = voce.Title ?? "", Artists = artisti, Artwork = copertina, Year = anno };
    }

    /// <summary>Un file scelto dal disco, coi suoi byte e il tipo da dichiarare.</summary>
    public static (byte[] Dati, string Tipo) Immagine(Uri file)
    {
        byte[] dati;
        try { dati = File.ReadAllBytes(file.IsFile ? file.LocalPath : file.OriginalString); }
        catch (Exception) { throw new Avviso("Can't read this image."); }
        var tipo = Path.GetExtension(file.IsFile ? file.LocalPath : file.AbsolutePath).ToLowerInvariant() switch
        {
            ".png" => "image/png",
            ".jpg" or ".jpeg" => "image/jpeg",
            ".webp" => "image/webp",
            ".gif" => "image/gif",
            _ => "application/octet-stream",
        };
        return (dati, tipo);
    }

    /// <summary>Quanti caratteri vede una persona (come <c>count</c> di Swift), non quante unità di testo.</summary>
    public static int Caratteri(string testo) => new StringInfo(testo).LengthInTextElements;

    /// <summary>I primi <paramref name="quanti"/> caratteri, come <c>prefix</c> di Swift.</summary>
    public static string Prefisso(string testo, int quanti)
    {
        var info = new StringInfo(testo);
        return info.LengthInTextElements <= quanti ? testo : info.SubstringByTextElements(0, quanti);
    }
}

// MARK: - Account

public sealed class ServerAccount(Server server) : Osservabile, IServizioAccount
{
    Account? account;
    string? codiceDiProva;

    public Account? Account { get => account; set => Imposta(ref account, value); }
    /// <summary>Solo nelle build di sviluppo, quando il server locale lo rimanda (<c>DEV_RETURN_CODES</c>): il codice da scrivere.</summary>
    public string? CodiceDiProva { get => codiceDiProva; set => Imposta(ref codiceDiProva, value); }

    ApiClient Client => server.Client;

    public async Task Registra(string email, string password, string handle, string nome)
    {
        var pulita = email.Trim();
        if (!ProvaAccount.SembraEmail(pulita)) throw new Avviso("This email doesn't look right.");
        if (password.Length < 8) throw new Avviso("The password needs at least 8 characters.");
        if (RegoleHandle.Difetto(handle) is { } difetto) throw new Avviso(difetto + ".");
        var mostrato = nome.Trim();
        var attesa = await AlServer.Fai(() => Client.SignUpAsync(pulita, password, handle, mostrato.Length == 0 ? null : mostrato), handle);
        Tieni(attesa.DevCode);
    }

    public async Task Verifica(string email, string codice)
    {
        var user = await AlServer.Fai(() => Client.VerifyAsync(email.Trim(), codice));
        await server.Entrato(user);
    }

    public async Task RimandaCodice(string email)
    {
        var codice = await AlServer.Fai(() => Client.ResendCodeAsync(email.Trim()));
        Tieni(codice);
    }

    public async Task Entra(string login, string password)
    {
        var chi = login.Trim();
        if (chi.Length == 0 || password.Length == 0) throw new Avviso("Enter your email or @name and your password.");
        PrivateUser user;
        try
        {
            user = await Client.LoginAsync(chi.StartsWith('@') ? chi[1..] : chi, password);
        }
        catch (ApiError errore) when (errore.Kind == ApiErrorKind.EmailNotVerified)
        {
            DiarioAccesso.Scrivi("password", "email not confirmed yet");
            throw new EmailDaConfermare(string.IsNullOrEmpty(errore.Email) ? chi : errore.Email);
        }
        catch (Exception errore)
        {
            DiarioAccesso.Scrivi("password", $"failed: {DiarioAccesso.Descrivi(errore)}");
            throw Testi.Avviso(errore);
        }
        await server.Entrato(user);
        DiarioAccesso.Scrivi("password", "signed in");
    }

    /// <summary>Entra con Discord nel browser predefinito; torna quando l'accesso è finito (o non è andato, o è annullato).</summary>
    public Task EntraConDiscord(CancellationToken annulla = default) => EntraNelBrowser(google: false, annulla);

    /// <summary>Entra con Google nel browser predefinito; torna quando l'accesso è finito (o non è andato, o è annullato).</summary>
    public Task EntraConGoogle(CancellationToken annulla = default) => EntraNelBrowser(google: true, annulla);

    /// <summary>
    /// L'accesso fatto nel browser, uguale per Google e Discord. L'app ascolta su 127.0.0.1 (<see cref="LoopbackReceiver"/>)
    /// e passa la porta al server, che alla fine riporta lì il browser col biglietto: niente domande del browser, con
    /// qualunque browser. Il biglietto si scambia con la sessione (<see cref="Server.EntraColBiglietto"/>) prima di
    /// tornare: o si è dentro, o arriva un <see cref="Avviso"/> da mostrare. Si aspetta al massimo cinque minuti; annullare
    /// (il tasto «Cancel» della pagina d'accesso) chiude tutto, come sul Mac. Ogni passo va nel diario dell'accesso.
    /// </summary>
    async Task EntraNelBrowser(bool google, CancellationToken annulla)
    {
        var nome = google ? "Google" : "Discord";
        var dove = nome.ToLowerInvariant();
        DiarioAccesso.Scrivi(dove, $"start, app {Marchio.Versione} on {Environment.OSVersion.VersionString}");
        using var ricevitore = new LoopbackReceiver(Marchio.Nome);
        int porta;
        try { porta = await ricevitore.StartAsync(); }
        catch (Exception errore)
        {
            DiarioAccesso.Scrivi(dove, $"receiver did not start: {DiarioAccesso.Descrivi(errore)}");
            throw new Avviso($"{Marchio.Nome} can't listen for the {nome} sign-in on this computer. Restart the app and try again.");
        }
        DiarioAccesso.Scrivi(dove, $"receiver listening on 127.0.0.1:{porta}");
        var tentativo = google ? Client.StartGoogleSignIn(returnPort: porta) : Client.StartDiscordSignIn(returnPort: porta);
        (int Stato, string? Codice) sondato;
        try { sondato = await Server.Sonda(tentativo.Url).WaitAsync(annulla); }
        catch (OperationCanceledException) when (annulla.IsCancellationRequested)
        {
            DiarioAccesso.Scrivi(dove, "cancelled");
            return;
        }
        catch (Exception errore)
        {
            DiarioAccesso.Scrivi(dove, $"start url not reachable: {errore.GetType().Name}");
            throw new Avviso("Can't reach the server. Check your connection.");
        }
        DiarioAccesso.Scrivi(dove, $"start url answered {sondato.Stato}{(sondato.Codice is { } codice ? " " + codice : "")}");
        if (sondato.Codice == "not_configured" || sondato.Stato == 404) throw new Avviso($"{nome} sign-in isn't set up yet.");
        if (sondato.Stato is < 300 or >= 400) throw new Avviso($"{nome} sign-in isn't available right now. Try again.");
        await AspettaIlBrowser(ricevitore, tentativo, nome, annulla);
    }

    /// <summary>
    /// Dal browser aperto al ritorno: il tentativo (col suo segreto) resta in <see cref="Server.DiscordInCorso"/> solo
    /// finché si aspetta. Annullato, scaduto o andato male, il ricevitore smette di ascoltare e il tentativo si dimentica:
    /// un accesso dopo non trova un segreto vecchio. Col biglietto si aspetta anche lo scambio: un errore lì arriva a chi
    /// ha chiamato come <see cref="Avviso"/>, mai in silenzio.
    /// </summary>
    internal async Task AspettaIlBrowser(LoopbackReceiver ricevitore, DiscordAttempt tentativo, string nome, CancellationToken annulla)
    {
        var dove = nome.ToLowerInvariant();
        server.DiscordInCorso = tentativo;
        server.AvvisoAccesso = null;
        try { ApriBrowser(tentativo.Url, nome); }
        catch (Avviso)
        {
            Dimentica(tentativo);
            throw;
        }
        DiarioAccesso.Scrivi(dove, "browser opened, waiting");
        LoopbackReceiver.Outcome esito;
        try
        {
            esito = await ricevitore.WaitAsync(300, annulla);
        }
        catch (LoopbackReceiver.Failure errore) when (errore.Kind == LoopbackReceiver.FailureKind.TimedOut)
        {
            DiarioAccesso.Scrivi(dove, "nothing came back from the browser in 5 minutes");
            Dimentica(tentativo);
            throw new Avviso($"The {nome} sign-in took too long. Try again.");
        }
        catch (LoopbackReceiver.Failure errore)
        {
            DiarioAccesso.Scrivi(dove, $"stopped waiting: {DiarioAccesso.Descrivi(errore)}");
            ricevitore.Cancel();
            Dimentica(tentativo);
            return;
        }
        server.PortaDavanti?.Invoke();
        DiarioAccesso.Scrivi(dove, esito.Ticket is not null ? "browser came back with a ticket" : $"browser came back with error {esito.Error ?? "-"}");
        if (esito.Ticket is not { } biglietto)
        {
            Dimentica(tentativo);
            throw new Avviso(Motivo(esito.Error, nome));
        }
        // il tentativo è usato: un secondo ritorno dal browser non trova più il segreto
        Dimentica(tentativo);
        if (!server.InUso)
        {
            DiarioAccesso.Scrivi(dove, "ignored: demo data in use");
            return;
        }
        await server.EntraColBiglietto(biglietto, tentativo.Verifier, nome);
    }

    /// <summary>
    /// Apre il browser predefinito. Se Windows non ci riesce (nessun browser predefinito, un indirizzo rifiutato) lo dice
    /// con un <see cref="Avviso"/> e una riga nel diario: prima si restava cinque minuti ad aspettare senza un perché.
    /// </summary>
    void ApriBrowser(Uri url, string nome)
    {
        try
        {
            server.ApriNelBrowser(url);
        }
        catch (Exception errore)
        {
            DiarioAccesso.Scrivi(nome.ToLowerInvariant(), $"browser did not open: {DiarioAccesso.Descrivi(errore)}");
            throw new Avviso($"Can't open your browser for {nome}. Check that Windows has a default browser and try again.");
        }
    }

    /// <summary>Toglie il tentativo in corso, solo se è ancora questo: uno partito dopo resta.</summary>
    void Dimentica(DiscordAttempt tentativo)
    {
        if (ReferenceEquals(server.DiscordInCorso, tentativo)) server.DiscordInCorso = null;
    }

    static string Nome(AccountEsterno esterno) => esterno == AccountEsterno.Google ? "Google" : "Discord";

    /// <summary>
    /// Collega Google o Discord all'account aperto, con lo stesso giro dell'accesso: il browser predefinito, il ritorno
    /// su 127.0.0.1, poi l'app chiude il collegamento con la sua sessione e il suo segreto.
    /// </summary>
    public async Task Collega(AccountEsterno esterno, CancellationToken annulla = default)
    {
        var nome = Nome(esterno);
        var dove = nome.ToLowerInvariant();
        DiarioAccesso.Scrivi(dove, "link: start");
        using var ricevitore = new LoopbackReceiver(Marchio.Nome);
        int porta;
        try { porta = await ricevitore.StartAsync(); }
        catch (Exception errore)
        {
            DiarioAccesso.Scrivi(dove, $"link: receiver did not start: {DiarioAccesso.Descrivi(errore)}");
            throw new Avviso($"{Marchio.Nome} can't listen for {nome} on this computer. Restart the app and try again.");
        }
        DiscordAttempt tentativo;
        try
        {
            tentativo = esterno == AccountEsterno.Google
                ? await Client.StartGoogleLinkAsync(returnPort: porta)
                : await Client.StartDiscordLinkAsync(returnPort: porta);
        }
        catch (ApiError errore) when (errore.Code == "not_configured")
        {
            DiarioAccesso.Scrivi(dove, "link: not configured on the server");
            throw new Avviso($"{nome} isn't set up yet.");
        }
        catch (Exception errore)
        {
            DiarioAccesso.Scrivi(dove, $"link: start failed: {DiarioAccesso.Descrivi(errore)}");
            throw new Avviso(Testi.Errore(errore));
        }
        ApriBrowser(tentativo.Url, nome);
        DiarioAccesso.Scrivi(dove, $"link: browser opened, waiting on 127.0.0.1:{porta}");
        LoopbackReceiver.Outcome esito;
        try
        {
            // annullare chiude il ricevitore: un ritorno dal browser dopo non collega più niente
            esito = await ricevitore.WaitAsync(300, annulla);
        }
        catch (LoopbackReceiver.Failure errore) when (errore.Kind == LoopbackReceiver.FailureKind.TimedOut)
        {
            DiarioAccesso.Scrivi(dove, "link: nothing came back from the browser in 5 minutes");
            throw new Avviso($"Connecting {nome} took too long. Try again.");
        }
        catch (LoopbackReceiver.Failure errore)
        {
            DiarioAccesso.Scrivi(dove, $"link: stopped waiting: {DiarioAccesso.Descrivi(errore)}");
            return;
        }
        server.PortaDavanti?.Invoke();
        DiarioAccesso.Scrivi(dove, esito.Ticket is not null ? "link: browser came back with a ticket" : $"link: browser came back with error {esito.Error ?? "-"}");
        if (esito.Ticket is not { } biglietto)
        {
            if (esito.Error is "google_taken" or "discord_taken")
                throw new Avviso($"This {nome} account is already connected to another {Marchio.Nome} account.");
            throw new Avviso(Motivo(esito.Error, nome));
        }
        try
        {
            if (esterno == AccountEsterno.Google) await Client.FinishGoogleLinkAsync(biglietto, tentativo.Verifier);
            else await Client.FinishDiscordLinkAsync(biglietto, tentativo.Verifier);
        }
        catch (Exception errore)
        {
            DiarioAccesso.Scrivi(dove, $"link: finish failed: {DiarioAccesso.Descrivi(errore)}");
            throw errore switch
            {
                ApiError { Code: "google_taken" or "discord_taken" } => new Avviso($"This {nome} account is already connected to another {Marchio.Nome} account."),
                ApiError { Kind: ApiErrorKind.InvalidTicket } => new Avviso($"Connecting {nome} expired. Try again."),
                _ => new Avviso(Testi.Errore(errore)),
            };
        }
        DiarioAccesso.Scrivi(dove, "link: connected");
        await RileggiAccount();
    }

    public async Task Scollega(AccountEsterno esterno)
    {
        try
        {
            if (esterno == AccountEsterno.Google) await Client.UnlinkGoogleAsync();
            else await Client.UnlinkDiscordAsync();
        }
        catch (ApiError errore) when (errore.Code == "last_sign_in_method")
        {
            throw new Avviso($"{Nome(esterno)} is the only way into this account. Connect another one or set a password first.");
        }
        catch (Exception errore)
        {
            throw new Avviso(Testi.Errore(errore));
        }
        await RileggiAccount();
    }

    /// <summary>
    /// L'account com'è adesso sul server: dopo un collegamento cambiano i modi per entrare. Se il server non risponde
    /// vale il profilo che il client ha già aggiornato da sé (collegato o scollegato), così la pagina non mente.
    /// </summary>
    async Task RileggiAccount()
    {
        try { Account = Converti.AccountDa((await Client.MeAsync()).User); }
        catch (Exception errore)
        {
            DiarioAccesso.Scrivi("account", $"reload failed: {DiarioAccesso.Descrivi(errore)}");
            if (Client.CurrentUser is { } ricordato) Account = Converti.AccountDa(ricordato);
        }
    }

    /// <summary>Il motivo, in parole semplici, per cui l'accesso nel browser non è andato.</summary>
    static string Motivo(string? codice, string nome) => codice switch
    {
        "google_denied" or "discord_denied" => $"{nome} didn't confirm the sign-in. Try again.",
        "google_unavailable" or "discord_unavailable" => $"{nome} isn't answering. Try again in a moment.",
        "google_conflict" => "An account with this email is connected to a different Google account. Sign in with your password.",
        "discord_conflict" => "An account with this email is connected to a different Discord account. Sign in with your password.",
        "google_taken" or "discord_taken" => $"This {nome} account is already connected to another {Marchio.Nome} account.",
        _ => "Something went wrong with the sign-in. Try again.",
    };

    /// <summary>
    /// Collega Discord all'account aperto: il ritorno arriva da <c>&lt;schema&gt;://discord?ticket=…</c>. Nessuna pagina lo
    /// chiama ancora (le Impostazioni non hanno il pulsante).
    /// </summary>
    public async Task CollegaDiscord()
    {
        var tentativo = await AlServer.Fai(() => Client.StartDiscordLinkAsync());
        server.DiscordInCorso = tentativo;
        try { ApriBrowser(tentativo.Url, "Discord"); }
        catch (Avviso)
        {
            Dimentica(tentativo);
            throw;
        }
    }

    public Task Esci() => server.Esci();

    public async Task ScegliHandle(string scritto)
    {
        var handle = HandleRules.Normalize(scritto);
        if (RegoleHandle.Difetto(handle) is { } difetto) throw new Avviso(difetto);
        var salvato = await AlServer.Fai(() => Client.UpdateProfileAsync(new ProfilePatch { Handle = handle }), handle);
        server.Sociale.Ricorda(salvato.User);
        if (Account is not null) Account = Converti.AccountDa(salvato.User);
        if (server.App is { } app)
        {
            try { app.Profilo = await server.Sociale.Profilo(null); }
            catch (Exception) { }
        }
    }

    /// <summary>
    /// Un account con la password la vuole ancora una volta, scritta nella pagina accanto al @nome; uno nato da Discord
    /// si conferma col proprio @nome. Prima la password si chiedeva con una funzione che su Windows nessuno impostava:
    /// il tasto «Delete forever» non faceva niente e non diceva niente.
    /// </summary>
    public async Task Elimina(string? password = null)
    {
        var user = await AlServer.Fai(async () => (await Client.MeAsync()).User);
        if (user.HasPassword)
        {
            if (Server.FuoriSchermo) return;
            if (string.IsNullOrEmpty(password)) throw new Avviso("Enter your password to delete your account.");
            await AlServer.Fai(() => Client.DeleteAccountAsync(password));
        }
        else
        {
            await AlServer.Fai(() => Client.DeleteAccountConfirmingHandleAsync(user.Handle));
        }
        server.Staccato(scaduta: false);
    }

    public async Task<EsitoHandle> HandleLibero(string handle)
    {
        if (RegoleHandle.Difetto(handle) is { } difetto) return new EsitoHandle(EsitoHandleTipo.NonValido, difetto);
        if (handle == Account?.Handle) return new EsitoHandle(EsitoHandleTipo.Libero);
        try
        {
            var esito = await Client.CheckHandleAsync(handle);
            if (esito.Available) return new EsitoHandle(EsitoHandleTipo.Libero);
            if (esito.Reason == HandleProblem.Reserved) return new EsitoHandle(EsitoHandleTipo.Riservato);
            if (esito.Reason == HandleProblem.Invalid) return new EsitoHandle(EsitoHandleTipo.NonValido, RegoleHandle.Spiegazione);
            return new EsitoHandle(EsitoHandleTipo.Occupato);
        }
        catch (Exception)
        {
            return new EsitoHandle(EsitoHandleTipo.NonValido, "Can't check right now");
        }
    }

    void Tieni(string? codice)
    {
#if DEBUG
        if (codice is not null) CodiceDiProva = codice;
#endif
    }
}
