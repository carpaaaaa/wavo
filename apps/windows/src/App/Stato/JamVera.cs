// Traduzione di apps/mac/Sources/App/Stato/JamVera.swift.
using PlayerCloud;
using PlayerModels;

namespace App.Stato;

/// <summary>
/// La jam vera: una stanza sul server, la sua coda e il suo tempo. Il lettore di questo computer la segue.
///
/// Il server tiene il tempo: dice dove era la riproduzione a una certa ora sua, e il client, che conosce lo scarto fra
/// il suo orologio e quello del server, calcola dove dovrebbe essere adesso. Ogni secondo il lettore viene allineato
/// (<see cref="Lettore.Allinea"/>): sotto il secondo e mezzo di scarto non si tocca niente, sopra si salta.
/// </summary>
public sealed class JamVera(ApiClient client, Lettore lettore) : Osservabile, IServizioJam, IStanza
{
    StatoJam? stato;
    string? rifiuto;
    JamClient? jam;
    CancellationTokenSource? giri;
    JamState? ultimo;
    string? mioId;
    string codice = "";

    public StatoJam? Stato { get => stato; private set => Imposta(ref stato, value); }
    /// <summary>Un comando rifiutato dalla stanza (per esempio un ospite che non può comandare), da mostrare una volta.</summary>
    public string? Rifiuto { get => rifiuto; private set => Imposta(ref rifiuto, value); }

    // MARK: IServizioJam

    public async Task Apri()
    {
        var nuova = await Prepara();
        try
        {
            await nuova.OpenAsync();
        }
        catch (ApiError errore)
        {
            // se ne ospito già una, ci rientro
            if (errore.HostedJamCode is not { } ospitata) throw new Avviso(TestiJam.Frase(errore));
            await nuova.JoinAsync(ospitata);
        }
        Partito(nuova);
    }

    public async Task Entra(string codice)
    {
        var nuova = await Prepara();
        try
        {
            await nuova.JoinAsync(codice);
        }
        catch (ApiError errore)
        {
            throw new Avviso(TestiJam.Frase(errore));
        }
        Partito(nuova);
    }

    public async Task Esci()
    {
        var vecchia = jam;
        Smetti();
        if (vecchia is not null) await vecchia.LeaveAsync();
    }

    public async Task Aggiungi(IReadOnlyList<Track> brani)
    {
        if (jam is { } j) await j.AddAsync(brani);
    }

    public async Task Togli(string voce)
    {
        if (jam is { } j) await j.RemoveAsync(voce);
    }

    public async Task Imposta(bool ospitiAggiungono, bool ospitiControllano)
    {
        if (jam is { } j) await j.SettingsAsync(ospitiAggiungono, ospitiControllano);
    }

    public async Task Invita(IReadOnlyList<string> persone)
    {
        if (Stato?.Codice is not { } c) return;
        await client.InviteToJamAsync(c, persone);
        if (Stato is { } s) Stato = s with { Invitati = s.Invitati.Union(persone).ToHashSet() };
    }

    // MARK: Dentro

    async Task<JamClient> Prepara()
    {
        if (jam is not null) await Esci();
        mioId = client.CurrentUser?.Id;
        return new JamClient(client);
    }

    /// <summary>Entrati: si ascolta la stanza, il lettore le passa i comandi, e ogni secondo si allinea il tempo.</summary>
    void Partito(JamClient nuova)
    {
        jam = nuova;
        codice = nuova.Code ?? "";
        lettore.Stanza = this;
        if (nuova.State is { } primo) Applica(primo);
        giri?.Cancel();
        var fine = new CancellationTokenSource();
        giri = fine;
        // tutti e due i giri partono da qui (dal filo dell'interfaccia) e ci tornano dopo ogni attesa
        _ = Ascolta(nuova, fine.Token);
        _ = Orologio(fine.Token);
    }

    async Task Ascolta(JamClient stanza, CancellationToken fine)
    {
        try
        {
            await foreach (var evento in stanza.Events().WithCancellation(fine))
            {
                if (fine.IsCancellationRequested || jam != stanza) return;
                switch (evento)
                {
                    case JamEvent.State s: Applica(s.Value); break;
                    case JamEvent.Error e: Rifiuto = TestiJam.Frase(e.Code); break;
                    case JamEvent.Status { Value: JamStatus.Closed }: Smetti(); return;
                }
            }
        }
        catch (OperationCanceledException) { }
    }

    async Task Orologio(CancellationToken fine)
    {
        try
        {
            while (!fine.IsCancellationRequested)
            {
                await Task.Delay(TimeSpan.FromSeconds(1), fine);
                Allinea();
            }
        }
        catch (OperationCanceledException) { }
    }

    void Smetti()
    {
        giri?.Cancel();
        giri = null;
        jam = null;
        ultimo = null;
        Stato = null;
        codice = "";
        if (ReferenceEquals(lettore.Stanza, this)) lettore.Stanza = null;
    }

    /// <summary>Lo stato della stanza nella forma delle pagine, e subito il lettore allineato.</summary>
    void Applica(JamState nuovo)
    {
        ultimo = nuovo;
        var persone = new Dictionary<string, Persona>();
        foreach (var p in nuovo.People) persone.TryAdd(p.UserId, PersonaDa(p));
        var coda = nuovo.Queue.Select(voce => new VoceRaccolta(voce.Id, voce.Track,
            voce.AddedBy is { } da && persone.TryGetValue(da, out var chi) ? chi : null, voce.AddedAt.Date)).ToList();
        var corrente = nuovo.Current is { } attuale ? nuovo.Queue.FirstOrDefault(q => q.Id == attuale.ItemId)?.Track : null;
        var padrone = persone.TryGetValue(nuovo.HostId, out var h) ? h : new Persona { Id = nuovo.HostId, Handle = "", Nome = "" };
        Stato = new StatoJam
        {
            Codice = codice, Padrone = padrone, Persone = nuovo.People.Select(p => persone[p.UserId]).ToList(),
            Coda = coda, Corrente = corrente,
            OspitiAggiungono = nuovo.Settings.GuestsCanAdd, OspitiControllano = nuovo.Settings.GuestsCanControl,
            SonoIlPadrone = nuovo.HostId == mioId, Invitati = Stato?.Invitati ?? new HashSet<string>(),
        };
        Allinea();
    }

    /// <summary>Il lettore suona quello che dice la stanza, dove dovrebbe essere adesso.</summary>
    void Allinea()
    {
        if (jam is not { } stanza || ultimo is not { } stato) return;
        var atteso = stanza.ExpectedPosition();
        var brano = atteso is { } punto ? stato.Queue.FirstOrDefault(q => q.Id == punto.ItemId)?.Track : null;
        lettore.Allinea(brano, stato.Queue.Select(q => q.Track).ToList(), (atteso?.PositionMs ?? 0) / 1000.0, atteso?.Playing ?? false);
    }

    Persona PersonaDa(JamPerson p) => new()
    {
        Id = p.UserId, Handle = p.Handle, Nome = p.DisplayName, Foto = Converti.Media(p.Avatar, client),
        Colore = Converti.Colore(p.Accent) ?? Converti.Tinta(p.UserId), Amicizia = p.UserId == mioId ? StatoAmicizia.Io : StatoAmicizia.Nessuno,
    };

    void Comando(Func<JamClient, Task> lavoro)
    {
        if (jam is not { } stanza) return;
        _ = Fai();

        async Task Fai()
        {
            try { await lavoro(stanza); }
            catch (Exception errore) { Rifiuto = TestiJam.Frase(errore); }
        }
    }

    // MARK: I comandi del lettore vanno alla stanza

    public void Suona(double da) => Comando(j => j.PlayAsync(da));
    public void Pausa() => Comando(j => j.PauseAsync());
    public void Vai(double a) => Comando(j => j.SeekAsync(a));
    public void Avanti() => Comando(j => j.SkipAsync(new JamSkipTarget.Next()));
    public void Indietro() => Comando(j => j.SkipAsync(new JamSkipTarget.Previous()));

    public void SuonaSubito(Track brano)
    {
        var qualcosaSuona = ultimo?.Current is not null;
        Comando(async j =>
        {
            await j.AddAsync([brano], next: true);
            if (qualcosaSuona) await j.SkipAsync(new JamSkipTarget.Next());
            else await j.PlayAsync();
        });
    }

    public void Aggiungi(Track brano, bool subitoDopo) => Comando(j => j.AddAsync([brano], subitoDopo));
}

/// <summary>Le frasi della jam, in parole semplici.</summary>
public static class TestiJam
{
    public static string Frase(JamErrorCode codice)
    {
        if (codice == JamErrorCode.Forbidden) return "Only the host can do that in this jam.";
        if (codice == JamErrorCode.QueueFull) return "The queue is full.";
        if (codice == JamErrorCode.EmptyQueue || codice == JamErrorCode.NothingPlaying) return "Add a song to the jam first.";
        if (codice == JamErrorCode.NotFound) return "That song isn't in the queue anymore.";
        return "The jam didn't accept that. Try again.";
    }

    public static string Frase(Exception errore)
    {
        if (errore is ApiError api)
        {
            switch (api.Kind)
            {
                case ApiErrorKind.NotFound: return "There's no jam with that code.";
                case ApiErrorKind.Forbidden: return "You can't join this jam.";
                case ApiErrorKind.NetworkDown: return "Can't reach the server.";
                case ApiErrorKind.Unauthorized: return "Sign in again to join a jam.";
            }
            if (api.HostedJamCode is not null) return "You're already hosting a jam.";
        }
        return "Something went wrong with the jam. Try again.";
    }
}
