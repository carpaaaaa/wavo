using App.Stato;

namespace App.Tests;

/// <summary>
/// Gli aggiornamenti con una fonte finta al posto di Velopack (che sul Mac non c'è): cosa si vede in ogni fase, cosa si
/// scarica e quando l'app si chiude per aggiornarsi. Mai la rete, mai l'istanza comune dell'app.
/// </summary>
public class AggiornamentiProve
{
    sealed class Finta : IFonteAggiornamenti
    {
        public bool Installata { get; init; } = true;
        public string? Pronta { get; set; }
        public string? SulSito { get; set; }
        public bool Rotta { get; set; }
        public int Cercate, Scaricate, Installate;

        public Task<string?> Cerca(CancellationToken annulla)
        {
            Cercate++;
            if (Rotta) throw new HttpRequestException("niente rete");
            return Task.FromResult(SulSito);
        }

        public Task Scarica(CancellationToken annulla)
        {
            Scaricate++;
            Pronta = SulSito;
            return Task.CompletedTask;
        }

        public void InstallaAllUscita() => Installate++;
    }

    [Fact]
    public async Task FuoriDaUnInstallazioneRestaSpento()
    {
        var finta = new Finta { Installata = false, SulSito = "9.9.9" };
        var a = new Aggiornamenti(finta);
        var uscite = 0;
        a.Accendi(finta, () => uscite++, primaAttesa: null);
        await a.CercaOra();
        a.Riavvia();
        Assert.Equal(Aggiornamenti.Fase.Spenti, a.Stato);
        Assert.Equal(0, finta.Cercate);
        Assert.Equal(0, uscite);
    }

    [Fact]
    public async Task SenzaVersioniNuoveNonScaricaNiente()
    {
        var finta = new Finta();
        var a = new Aggiornamenti(finta);
        a.Accendi(finta, () => { }, primaAttesa: null);
        Assert.Equal(Aggiornamenti.Fase.Fermi, a.Stato);
        await a.CercaOra();
        Assert.Equal(Aggiornamenti.Fase.Fermi, a.Stato);
        Assert.Equal((1, 0), (finta.Cercate, finta.Scaricate));
        Assert.Null(a.VersioneNuova);
    }

    [Fact]
    public async Task UnaVersioneNuovaSiScaricaEAspettaIlRiavvio()
    {
        var finta = new Finta { SulSito = "0.1.2" };
        var a = new Aggiornamenti(finta);
        var fasi = new List<Aggiornamenti.Fase>();
        a.PropertyChanged += (_, e) => { if (e.PropertyName == nameof(Aggiornamenti.Stato)) fasi.Add(a.Stato); };
        var uscite = 0;
        a.Accendi(finta, () => uscite++, primaAttesa: null);
        await a.CercaOra();
        Assert.Equal([Aggiornamenti.Fase.Fermi, Aggiornamenti.Fase.Cerca, Aggiornamenti.Fase.Scarica, Aggiornamenti.Fase.Pronto], fasi);
        Assert.Equal("0.1.2", a.VersioneNuova);
        // pronta: non si cerca e non si scarica più
        await a.CercaOra();
        Assert.Equal((1, 1), (finta.Cercate, finta.Scaricate));
        // «Restart to update»: prima l'installatore che aspetta, poi l'app che si chiude da sé
        Assert.Equal(0, uscite);
        a.Riavvia();
        Assert.Equal((1, 1), (finta.Installate, uscite));
    }

    [Fact]
    public void UnaVersioneGiaScaricataEPrimaDiTutto()
    {
        var finta = new Finta { Pronta = "0.1.3" };
        var a = new Aggiornamenti(finta);
        a.Accendi(finta, () => { }, primaAttesa: null);
        Assert.Equal(Aggiornamenti.Fase.Pronto, a.Stato);
        Assert.Equal("0.1.3", a.VersioneNuova);
    }

    [Fact]
    public async Task SenzaReteSiRiprovaAlGiroDopo()
    {
        var finta = new Finta { SulSito = "0.1.2", Rotta = true };
        var a = new Aggiornamenti(finta);
        var uscite = 0;
        a.Accendi(finta, () => uscite++, primaAttesa: null);
        await a.CercaOra();
        Assert.Equal(Aggiornamenti.Fase.Errore, a.Stato);
        // con un errore niente riavvio
        a.Riavvia();
        Assert.Equal((0, 0), (finta.Installate, uscite));
        finta.Rotta = false;
        await a.CercaOra();
        Assert.Equal(Aggiornamenti.Fase.Pronto, a.Stato);
    }

    [Fact]
    public async Task IlGiroAutomaticoCercaDaSolo()
    {
        var finta = new Finta { SulSito = "0.1.2" };
        var a = new Aggiornamenti(finta);
        a.Accendi(finta, () => { }, primaAttesa: TimeSpan.FromMilliseconds(20));
        for (var i = 0; i < 200 && a.Stato != Aggiornamenti.Fase.Pronto; i++) await Task.Delay(25);
        Assert.Equal(Aggiornamenti.Fase.Pronto, a.Stato);
        Assert.Equal(1, finta.Cercate);
    }

    [Fact]
    public void LAppDelleProveNonSiAggiorna()
    {
        // l'istanza comune resta spenta finché l'app vera non la accende (e sul Mac non la accende mai)
        Aggiornamenti.Avvia(() => throw new InvalidOperationException("non deve chiudere niente"));
        Assert.Equal(Aggiornamenti.Fase.Spenti, Aggiornamenti.Comune.Stato);
        Assert.EndsWith("/download/windows", Aggiornamenti.Indirizzo);
        Assert.StartsWith(Marchio.Server, Aggiornamenti.Indirizzo);
    }
}
