using System.Net;
using System.Reflection;
using Avalonia.Headless.XUnit;
using Avalonia.Threading;
using App.Stato;
using App.Viste;
using PlayerCloud;
using PlayerModels;

namespace App.Tests;

/// <summary>
/// «Listen along»: seguire la sessione di qualcuno senza stanza. Il lettore va dove va lui (brano, punto, pausa), un
/// comando della persona smette di seguire e lo dice al server, la sessione finita si ferma con «{nome} stopped sharing…». Più le
/// scelte di privacy nuove e «solo gli amici aggiungono» nelle jam.
/// </summary>
public class AscoltoInsiemeProve
{
    /// <summary>Il servizio sociale di prova: la sessione la decide la prova, e si tiene chi si è lasciato.</summary>
    public class SocialeFinto : DispatchProxy
    {
        public SessioneAscolto? Prossima;
        public int Chieste;
        public readonly List<string> Lasciate = [];
        protected override object? Invoke(MethodInfo? metodo, object?[]? argomenti)
        {
            switch (metodo!.Name)
            {
                case nameof(IServizioSociale.Sessione):
                    Chieste++;
                    return Task.FromResult(Prossima);
                case nameof(IServizioSociale.LasciaSessione):
                    Lasciate.Add((string)argomenti![0]!);
                    return Task.CompletedTask;
                default:
                    throw new NotSupportedException(metodo.Name);
            }
        }
    }

    /// <summary>Una jam qualunque, per vedere che dentro una jam non si comincia a seguire.</summary>
    public class StanzaFinta : DispatchProxy
    {
        protected override object? Invoke(MethodInfo? metodo, object?[]? argomenti) => null;
    }

    sealed class Spento : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage r, CancellationToken c) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.ServiceUnavailable));
    }

    static readonly Persona Ada = new() { Id = "u-ada", Handle = "ada", Nome = "Ada", Amicizia = StatoAmicizia.Amico };

    static Track Brano(string chiave) => new() { Key = chiave, Title = chiave.ToUpperInvariant(), Artists = [new ArtistRef("Artista")], DurationMs = 300_000 };

    static SessioneAscolto Sessione(Track brano, double posizione, bool suona = true, int ascoltatori = 1) =>
        new(Ada, brano, suona, posizione, ascoltatori);

    static bool Aspetta(Func<bool> condizione, double secondi = 5)
    {
        var limite = DateTime.UtcNow.AddSeconds(secondi);
        while (DateTime.UtcNow < limite)
        {
            Dispatcher.UIThread.RunJobs();
            if (condizione()) return true;
            Thread.Sleep(5);
        }
        Dispatcher.UIThread.RunJobs();
        return condizione();
    }

    static (IServizioSociale Servizio, SocialeFinto Finto) Finto()
    {
        var servizio = DispatchProxy.Create<IServizioSociale, SocialeFinto>();
        return (servizio, (SocialeFinto)(object)servizio);
    }

    /// <summary>Un ascolto con l'attesa fra un giro e l'altro comandata a mano: ogni <c>Giro()</c> lascia passare una richiesta.</summary>
    sealed class Banco
    {
        public readonly Lettore Lettore = new();
        public readonly SocialeFinto Finto;
        public readonly AscoltoInsieme Ascolto;
        readonly SemaphoreSlim cancello = new(0);

        public Banco()
        {
            var (servizio, finto) = AscoltoInsiemeProve.Finto();
            Finto = finto;
            Ascolto = new AscoltoInsieme(Lettore, () => servizio, async (_, annulla) => await cancello.WaitAsync(annulla));
        }

        public void Giro()
        {
            var prima = Finto.Chieste;
            cancello.Release();
            Assert.True(Aspetta(() => Finto.Chieste > prima), "il giro non ha chiesto la sessione");
            Dispatcher.UIThread.RunJobs();
        }

        public void Inizia(SessioneAscolto sessione)
        {
            Finto.Prossima = sessione;
            var inizio = Ascolto.Inizia(Ada);
            Assert.True(Aspetta(() => inizio.IsCompleted), "Inizia non finisce");
            Assert.True(inizio.Result);
        }
    }

    [AvaloniaFact]
    public void SegueBranoPuntoPausaEFineDellaSessione()
    {
        var banco = new Banco();
        Track a = Brano("a"), b = Brano("b");
        banco.Inizia(Sessione(a, 30, ascoltatori: 2));
        Assert.Same(banco.Ascolto, banco.Lettore.Stanza);
        Assert.Equal("u-ada", banco.Ascolto.Chi?.Id);
        Assert.Equal(2, banco.Ascolto.Ascoltatori);
        Assert.Equal("a", banco.Lettore.Corrente?.Key);
        Assert.True(banco.Lettore.Suonando);

        // un altro brano: si passa a quello
        banco.Finto.Prossima = Sessione(b, 50);
        banco.Giro();
        Assert.Equal("b", banco.Lettore.Corrente?.Key);

        // stesso brano ma lui è molto più avanti: si salta lì
        banco.Finto.Prossima = Sessione(b, 120);
        banco.Giro();
        Assert.InRange(banco.Lettore.PosizioneOra(), 119, 121.5);

        // in pausa da lui, in pausa qui; poi riparte
        banco.Finto.Prossima = Sessione(b, 125, suona: false);
        banco.Giro();
        Assert.False(banco.Lettore.Suonando);
        banco.Finto.Prossima = Sessione(b, 125, suona: true);
        banco.Giro();
        Assert.True(banco.Lettore.Suonando);
        Assert.Equal("u-ada", banco.Ascolto.Chi?.Id);

        // la sessione non c'è più (404): si smette, e non serve dirlo al server
        banco.Finto.Prossima = null;
        banco.Giro();
        Assert.Null(banco.Ascolto.Chi);
        Assert.Null(banco.Lettore.Stanza);
        Assert.Equal("Ada stopped sharing. You're listening on your own now.", banco.Ascolto.Avviso);
        Assert.Empty(banco.Finto.Lasciate);
    }

    [AvaloniaFact]
    public void UnBranoSceltoAManoSmetteDiSeguireELoDiceAlServer()
    {
        var banco = new Banco();
        banco.Inizia(Sessione(Brano("a"), 10));
        var mio = Brano("mio");
        banco.Lettore.Suona(mio);
        Assert.Null(banco.Ascolto.Chi);
        Assert.Null(banco.Lettore.Stanza);
        Assert.Equal("mio", banco.Lettore.Corrente?.Key);
        Assert.True(Aspetta(() => banco.Finto.Lasciate.Count == 1));
        Assert.Equal(["ada"], banco.Finto.Lasciate);
    }

    [AvaloniaFact]
    public void PausaASaltoSmettonoDiSeguire()
    {
        var banco = new Banco();
        banco.Inizia(Sessione(Brano("a"), 10));
        banco.Lettore.Alterna();
        Assert.Null(banco.Ascolto.Chi);
        Assert.False(banco.Lettore.Suonando);
        Assert.True(Aspetta(() => banco.Finto.Lasciate.Count == 1));

        banco.Inizia(Sessione(Brano("a"), 10));
        banco.Lettore.Avanti();
        Assert.Null(banco.Ascolto.Chi);
        Assert.True(Aspetta(() => banco.Finto.Lasciate.Count == 2));
    }

    [AvaloniaFact]
    public void StopLoDiceAlServer()
    {
        var banco = new Banco();
        banco.Inizia(Sessione(Brano("a"), 10));
        banco.Ascolto.Ferma();
        Assert.Null(banco.Ascolto.Chi);
        Assert.Null(banco.Lettore.Stanza);
        Assert.True(Aspetta(() => banco.Finto.Lasciate.Count == 1));
    }

    [AvaloniaFact]
    public void SenzaSessioneNonSiComincia()
    {
        var banco = new Banco();
        banco.Finto.Prossima = null;
        var inizio = banco.Ascolto.Inizia(Ada);
        Assert.True(Aspetta(() => inizio.IsCompleted));
        Assert.False(inizio.Result);
        Assert.Null(banco.Ascolto.Chi);
        Assert.Null(banco.Lettore.Stanza);
    }

    [AvaloniaFact]
    public void DentroUnaJamNonSiComincia()
    {
        var banco = new Banco();
        banco.Lettore.Stanza = DispatchProxy.Create<IStanza, StanzaFinta>();
        banco.Finto.Prossima = Sessione(Brano("a"), 10);
        var inizio = banco.Ascolto.Inizia(Ada);
        Assert.True(Aspetta(() => inizio.IsCompleted));
        Assert.IsType<Avviso>(inizio.Exception?.InnerException);
        Assert.Equal(0, banco.Finto.Chieste);
        Assert.Null(banco.Ascolto.Chi);
    }

    [AvaloniaFact]
    public void IlTastoPlayDegliAmiciSenzaSessioneSuonaIlBranoDaCapo()
    {
        var app = new AppModel(new Rete(new HttpClient(new Spento())));
        var (servizio, finto) = Finto();
        finto.Prossima = null;
        app.Servizi.Sociale = servizio;
        var brano = Brano("suo");
        VistaAmici.AscoltaCon(app, new AmicoInAscolto("u-ada", "Ada", "ada", null, 0, brano, true));
        Assert.True(Aspetta(() => app.Lettore.Corrente?.Key == "suo"), "senza sessione il brano non parte");
        Assert.Equal(1, finto.Chieste);
        Assert.False(app.Ascolto.Attivo);
        Assert.True(app.Lettore.PosizioneOra() < 2);
    }

    [AvaloniaFact]
    public void IlTastoPlayDegliAmiciConSessioneSegue()
    {
        var app = new AppModel(new Rete(new HttpClient(new Spento())));
        var (servizio, finto) = Finto();
        finto.Prossima = Sessione(Brano("suo"), 90);
        app.Servizi.Sociale = servizio;
        VistaAmici.AscoltaCon(app, new AmicoInAscolto("u-ada", "Ada", "ada", null, 0, Brano("suo"), true));
        Assert.True(Aspetta(() => app.Ascolto.Attivo), "con la sessione non si segue");
        Assert.Same(app.Ascolto, app.Lettore.Stanza);
        app.Ascolto.Ferma();
    }

    [AvaloniaFact]
    public void UscendoDallAccountSiSmetteDiSeguire()
    {
        var server = Server.Comune;
        var proprieta = typeof(Server).GetProperty(nameof(Server.App))!;
        var appDiPrima = server.App;
        try
        {
            var app = new AppModel(new Rete(new HttpClient(new Spento())));
            server.Collega(app);
            var (servizio, finto) = Finto();
            finto.Prossima = Sessione(Brano("a"), 10);
            app.Servizi.Sociale = servizio;
            var inizio = app.Ascolto.Inizia(Ada);
            Assert.True(Aspetta(() => inizio.IsCompleted && app.Ascolto.Attivo));
            app.Ascoltatori = new Ascoltatori(2, [Ada]);

            server.Staccato(scaduta: false);

            Assert.False(app.Ascolto.Attivo);
            Assert.Null(app.Lettore.Stanza);
            Assert.Equal(0, app.Ascoltatori.Quanti);
            Assert.True(Aspetta(() => finto.Lasciate.Count == 1));
        }
        finally
        {
            proprieta.SetValue(server, appDiPrima);
        }
    }

    [AvaloniaFact]
    public void InvitareInJamApreLaJamEInvitaSenzaToccareLaCoda()
    {
        var app = new AppModel(new Rete(new HttpClient(new Spento())));
        var jam = new ProvaJam(app.Servizi.Mondo!);
        IServizioJam servizio = jam;
        var invito = servizio.InvitaInJam(Ada);
        Assert.True(Aspetta(() => invito.IsCompleted), "l'invito non finisce");
        Assert.Null(invito.Exception);
        Assert.NotNull(jam.Stato);
        Assert.True(jam.Stato!.SonoIlPadrone);
        Assert.Contains("u-ada", jam.Stato.Invitati);
        Assert.Empty(jam.Stato.Coda);
        Assert.Null(jam.Stato.Corrente);

        // già nella jam: si invita in quella, senza aprirne un'altra
        var codice = jam.Stato.Codice;
        var altra = Ada with { Id = "u-ben", Handle = "ben", Nome = "Ben" };
        var secondo = servizio.InvitaInJam(altra);
        Assert.True(Aspetta(() => secondo.IsCompleted));
        Assert.Equal(codice, jam.Stato.Codice);
        Assert.Contains("u-ben", jam.Stato.Invitati);
    }

    // Le scelte nuove della riservatezza

    [Fact]
    public void LaRiservatezzaLeggeChiPuoAscoltareEIGusti()
    {
        var r = ServerSociale.DaPrivacy(new PrivacySettings { ListenAlong = ListenAlongPolicy.FriendsFollowers, ShareTaste = true, TasteAudience = TasteAudience.Everyone });
        Assert.Equal(ChiAscolta.AmiciEFollower, r.AscoltoInsieme);
        Assert.True(r.CondividiGusti);
        Assert.True(r.GustiATutti);
        var serie = ServerSociale.DaPrivacy(new PrivacySettings());
        Assert.Equal(ChiAscolta.Amici, serie.AscoltoInsieme);
        Assert.False(serie.GustiATutti);
        Assert.Equal(ChiAscolta.Nessuno, ServerSociale.DaPrivacy(new PrivacySettings { ListenAlong = ListenAlongPolicy.Off }).AscoltoInsieme);
        Assert.Equal(ChiAscolta.Tutti, ServerSociale.DaPrivacy(new PrivacySettings { ListenAlong = ListenAlongPolicy.Everyone }).AscoltoInsieme);
    }

    [Fact]
    public void OgniSceltaHaLaSuaPolitica()
    {
        foreach (var chi in Enum.GetValues<ChiAscolta>())
            Assert.Equal(chi, ServerSociale.DaPrivacy(new PrivacySettings { ListenAlong = ServerSociale.Politica(chi) }).AscoltoInsieme);
        Assert.Equal(ListenAlongPolicy.Off, ServerSociale.Politica(ChiAscolta.Nessuno));
    }

    [Fact]
    public void UniteTieneLeSceltaNuoveToccate()
    {
        var vere = new Riservatezza { AscoltoInsieme = ChiAscolta.Tutti, GustiATutti = true };
        Assert.Equal(ChiAscolta.Tutti, Riservatezza.Unite(vere, new Riservatezza()).AscoltoInsieme);
        Assert.True(Riservatezza.Unite(vere, new Riservatezza()).GustiATutti);
        Assert.Equal(ChiAscolta.Nessuno, Riservatezza.Unite(vere, new Riservatezza { AscoltoInsieme = ChiAscolta.Nessuno }).AscoltoInsieme);
    }

    [Fact]
    public void SoloGliAmiciDelPadroneAggiungono()
    {
        var jam = new StatoJam { Codice = "ABCDEF", Padrone = Ada, OspitiAggiungono = true, SoloAmiciAggiungono = true };
        Assert.False(jam.PossoAggiungere);
        Assert.True((jam with { AmicoDelPadrone = true }).PossoAggiungere);
        Assert.True((jam with { SonoIlPadrone = true }).PossoAggiungere);
        Assert.True((jam with { SoloAmiciAggiungono = false }).PossoAggiungere);
        Assert.False((jam with { OspitiAggiungono = false, AmicoDelPadrone = true }).PossoAggiungere);
    }
}
