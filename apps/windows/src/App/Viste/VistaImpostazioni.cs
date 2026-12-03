// Traduzione di apps/mac/Sources/App/Viste/VistaImpostazioni.swift. La presenza su Discord e l'indirizzo del server
// salvato arrivano con i servizi veri (PlayerWindows, le impostazioni su disco): qui la pagina li mostra già.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using static App.Design.Pezzi;
using static App.Design.PezziSociali;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>Le impostazioni: aspetto, sorgenti, Discord, importazione, account e, in fondo, l'indirizzo del server.</summary>
public sealed class VistaImpostazioni : UserControl
{
    /// <summary>L'indirizzo del server scelto (sul Mac <c>@AppStorage("server")</c>): lo ricorda il Server.</summary>
    public static string Server
    {
        get => global::App.Stato.Server.IndirizzoSalvato is { Length: > 0 } salvato ? salvato : global::App.Marchio.Server;
        set => global::App.Stato.Server.IndirizzoSalvato = value;
    }
    /// <summary>«Show what you listen to on Discord» (sul Mac lo tiene <c>PresenzaDiscord</c>, che lo ricorda).</summary>
    public static bool DiscordAcceso { get => PresenzaDiscord.Comune.Attiva; set => PresenzaDiscord.Comune.Attiva = value; }

    readonly AppModel app;
    readonly ScrollViewer scorre = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Hidden, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    List<VoceSorgente> sorgenti = [];
    bool chiedeElimina;
    /// <summary>Il collegamento di Google o Discord in corso (si aspetta il browser) e l'ultimo avviso.</summary>
    AccountEsterno? collegando;
    CancellationTokenSource? collegamento;
    string? avvisoCollega;
    string conferma = "";
    /// <summary>La password per eliminare l'account, se ne ha una: non resta in memoria oltre il riquadro.</summary>
    string passwordElimina = "";
    string? avviso;

    public VistaImpostazioni(AppModel app)
    {
        this.app = app;
        Content = scorre;
        Disegna();
        if (app.Servizi.Account is System.ComponentModel.INotifyPropertyChanged conto) this.Osserva(conto, Disegna, nameof(IServizioAccount.Account));
        this.Osserva(app.Aspetto, Disegna);
        this.Osserva(Aggiornamenti.Comune, Disegna);
        Lavori.Avvia(async () =>
        {
            IReadOnlyList<VoceSorgente> lette = [];
            try { lette = await app.Servizi.Impostazioni.Sorgenti(); } catch { }
            await Dispatcher.UIThread.InvokeAsync(() => { sorgenti = lette.ToList(); Disegna(); });
        });
    }

    void Disegna()
    {
        var sinistra = Pila(20, SezioneAspetto(), SezioneSorgenti());
        var destra = Pila(20, SezioneDiscord(), SezioneImporta(), SezioneAccount(), SezioneAggiornamenti(), SezioneAvanzate());
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("*,*"), ColumnSpacing = 20 };
        g.Children.Add(sinistra);
        Grid.SetColumn(destra, 1);
        g.Children.Add(destra);
        sinistra.VerticalAlignment = destra.VerticalAlignment = VerticalAlignment.Top;
        // fino a 1160, attaccato a sinistra
        var largo = new Grid { ColumnDefinitions = { new ColumnDefinition(GridLength.Star) { MaxWidth = 1160 }, new ColumnDefinition(GridLength.Auto) } };
        largo.Children.Add(g);
        largo.Margin = new Thickness(Tema.Margine, 14, Tema.Margine, Tema.SottoLettore);
        var dove = scorre.Offset;
        scorre.Content = largo;
        scorre.Offset = dove;
    }

    // MARK: Aspetto

    Control SezioneAspetto()
    {
        var a = app.Aspetto;
        return Tessera(16, TitoloTessera("Appearance"),
            Riga("Theme", new Segmenti<Aspetto.Modo>([(Aspetto.Modo.Sistema, "System"), (Aspetto.Modo.Chiaro, "Light"), (Aspetto.Modo.Scuro, "Dark")], a.ModoTema, m => a.ModoTema = m) { Width = 250 }),
            Riga("Accent", new SceltaColore(a.AccentoHex, "Accent", c => a.AccentoHex = c, anteprima: a.Anteprima)),
            new RigaInterruttore("Reduce profile effects", "Backgrounds, animated names and moving images stay still", Movimenti.Riduci, v => Movimenti.Riduci = v));
    }

    static Control Riga(string titolo, Control controllo)
    {
        controllo.VerticalAlignment = VerticalAlignment.Center;
        return FilaLarga(12, Testo(titolo, 13, Peso.Semi).Allinea(v: VerticalAlignment.Center).Allarga(), controllo);
    }

    // MARK: Sorgenti

    Control SezioneSorgenti()
    {
        var testa = Pila(3, TitoloTessera("Sources"),
            Testo("Where the music comes from. For each song the enabled sources are asked, from the first down: drag to change the order.", 12, Peso.Medio, "Inchiostro2", righe: 4));
        var elenco = new StackPanel();
        for (var posto = 0; posto < sorgenti.Count; posto++)
        {
            if (posto > 0) elenco.Children.Add(Filo().Margine(30, 0, 0, 0));
            elenco.Children.Add(RigaSorgente(sorgenti[posto], posto));
        }
        return Tessera(12, testa, elenco);
    }

    Control RigaSorgente(VoceSorgente voce, int posto)
    {
        // la maniglia: trascinandola su o giù la sorgente cambia posto (una riga ogni 40 punti circa)
        var maniglia = new Panel { Width = 18, Height = 28, Background = Brushes.Transparent, Cursor = new Cursor(StandardCursorType.SizeNorthSouth),
            Children = { new Icona { Nome = "line.3.horizontal", Misura = 12 }.Colore(Icona.ColoreProperty, "Inchiostro3") } };
        ToolTip.SetTip(maniglia, "Drag to change the order");
        Avalonia.Automation.AutomationProperties.SetName(maniglia, $"Move {voce.Nome}");
        double? partenza = null;
        maniglia.PointerPressed += (_, e) => { partenza = e.GetPosition(this).Y; e.Pointer.Capture(maniglia); };
        maniglia.PointerReleased += (_, e) =>
        {
            e.Pointer.Capture(null);
            if (partenza is not double p) return;
            var passi = (int)Math.Round((e.GetPosition(this).Y - p) / 52);
            partenza = null;
            if (passi != 0) Sposta(posto, passi);
        };
        var righe = Pila(2, Testo(voce.Nome, 13, Peso.Semi), Testo(voce.Spiegazione, 12, Peso.Medio, "Inchiostro2", righe: 3));
        righe.VerticalAlignment = VerticalAlignment.Center;
        var interruttore = new Interruttore(voce.Accesa, voce.Nome, accesa =>
        {
            Cambia(voce.Id, v => v with { Accesa = accesa });
            Lavori.Avvia(() => app.Servizi.Impostazioni.ImpostaSorgente(voce.Id, accesa));
            Disegna();
        });
        var pila = Pila(10, FilaLarga(12, maniglia, righe.Allarga(), interruttore));
        // il lettore web ha due scelte in più: l'accesso e le pubblicità
        if (voce.BloccaPubblicita is bool blocca && voce.Accesa)
        {
            var accesso = Premi(new Border
            {
                Height = 28, Padding = new Thickness(12, 0), CornerRadius = new CornerRadius(14),
                Child = Testo(voce.AccessoFatto ? "Sign out" : "Sign in", 12, Peso.Grassetto).Allinea(v: VerticalAlignment.Center),
            }.Fondo("Fondo"), () =>
            {
                var fatto = !voce.AccessoFatto;
                Cambia(voce.Id, v => v with { AccessoFatto = fatto });
                Lavori.Avvia(() => app.Servizi.Impostazioni.ImpostaAccessoFatto(voce.Id, fatto));
                Disegna();
            });
            var pubblicita = new Interruttore(blocca, "Block ads", nuovo =>
            {
                Cambia(voce.Id, v => v with { BloccaPubblicita = nuovo });
                Lavori.Avvia(() => app.Servizi.Impostazioni.ImpostaBloccaPubblicita(voce.Id, nuovo));
            }) { RenderTransform = new ScaleTransform(0.82, 0.82) };
            var fila = FilaLarga(12, Testo("Block ads", 12.5, Peso.Semi).Allinea(v: VerticalAlignment.Center), pubblicita, new Panel().Allarga(), accesso);
            fila.Margin = new Thickness(30, 0, 0, 0);
            pila.Children.Add(fila);
        }
        pila.Margin = new Thickness(0, 11);
        return pila;
    }

    void Cambia(string id, Func<VoceSorgente, VoceSorgente> modifica)
    {
        var posto = sorgenti.FindIndex(v => v.Id == id);
        if (posto >= 0) sorgenti[posto] = modifica(sorgenti[posto]);
    }

    void Sposta(int posto, int passo)
    {
        var arrivo = Math.Clamp(posto + passo, 0, sorgenti.Count - 1);
        if (arrivo == posto) return;
        var voce = sorgenti[posto];
        sorgenti.RemoveAt(posto);
        sorgenti.Insert(arrivo, voce);
        var ordine = sorgenti.Select(v => v.Id).ToList();
        Lavori.Avvia(() => app.Servizi.Impostazioni.OrdinaSorgenti(ordine));
        Disegna();
    }

    // MARK: Discord

    Control SezioneDiscord() => Tessera(10, TitoloTessera("Discord"),
        new RigaInterruttore("Show what you listen to on Discord", "Title, artist and cover in your status, while the music plays", DiscordAcceso, v => DiscordAcceso = v));

    // MARK: Importa

    Control SezioneImporta()
    {
        var spiega = Testo("Bring your playlists and liked songs here from another service.", 13, Peso.Medio, "Inchiostro2", righe: 3);
        spiega.VerticalAlignment = VerticalAlignment.Center;
        var importa = new Pillola("Import", () => app.Foglio = Foglio.Importa) { VerticalAlignment = VerticalAlignment.Center };
        return Tessera(10, TitoloTessera("Import"), FilaLarga(12, spiega.Allarga(), importa));
    }

    // MARK: Account

    Control SezioneAccount()
    {
        var pila = new List<Control?> { TitoloTessera("Account") };
        if (app.Servizi.Account.Account is { } account)
        {
            var dati = Pila(10);
            if (account.Email.Length > 0) dati.Children.Add(Dato("Email", account.Email));
            dati.Children.Add(Dato("Name", "@" + account.Handle));
            dati.Children.Add(RigaEsterno(AccountEsterno.Google, account.Google, null));
            dati.Children.Add(RigaEsterno(AccountEsterno.Discord, account.Discord is not null, account.Discord is { } d ? "@" + d : null));
            if (avvisoCollega is not null) dati.Children.Add(RigaAvviso(avvisoCollega));
            pila.Add(dati);
            pila.Add(Fila(8,
                Pulsante("Sign out", () => Lavori.Avvia(() => app.Servizi.Account.Esci())),
                Pulsante(chiedeElimina ? "Cancel" : "Delete account", () => { chiedeElimina = !chiedeElimina; conferma = ""; passwordElimina = ""; avviso = null; Disegna(); })));
            if (chiedeElimina) pila.Add(Eliminazione(account));
        }
        return Tessera(14, pila.ToArray());
    }

    /// <summary>Per eliminare l'account bisogna scrivere il proprio nome: non si fa per sbaglio.</summary>
    Control Eliminazione(Account account)
    {
        bool Confermato() => conferma.Trim('@', ' ').ToLowerInvariant() == account.Handle && (!account.Password || passwordElimina.Length > 0);
        var t = Testo("Delete forever", 12.5, Peso.Grassetto, "Fondo");
        t.VerticalAlignment = VerticalAlignment.Center;
        var elimina = Premi(new Border { Height = 34, Padding = new Thickness(16, 0), CornerRadius = new CornerRadius(17), Child = t }.Fondo("Inchiostro"), () => Lavori.Avvia(async () =>
        {
            try { await app.Servizi.Account.Elimina(account.Password ? passwordElimina : null); }
            catch (Exception e) { avviso = e.Message; await Dispatcher.UIThread.InvokeAsync(Disegna); }
        }));
        elimina.IsEnabled = Confermato();
        elimina.Opacity = Confermato() ? 1 : 0.35;
        elimina.VerticalAlignment = VerticalAlignment.Center;
        void Aggiorna() { elimina.IsEnabled = Confermato(); elimina.Opacity = Confermato() ? 1 : 0.35; }
        var campo = new Campo(account.Handle, conferma, s => { conferma = s; Aggiorna(); }, prefisso: "@", fondo: "Fondo", altezza: 34);
        var spiega = account.Password
            ? $"Your profile, playlists, friendships and badges are deleted forever. To confirm, type @{account.Handle} and your password."
            : $"Your profile, playlists, friendships and badges are deleted forever. To confirm, type @{account.Handle}.";
        var pila = Pila(10, Testo(spiega, 12.5, Peso.Medio, "Inchiostro2", righe: 3));
        if (account.Password)
        {
            pila.Children.Add(campo);
            var segreto = new Campo("Password", passwordElimina, s => { passwordElimina = s; Aggiorna(); }, sicuro: true, fondo: "Fondo", altezza: 34);
            pila.Children.Add(FilaLarga(8, segreto.Allarga(), elimina));
        }
        else pila.Children.Add(FilaLarga(8, campo.Allarga(), elimina));
        if (avviso is not null) pila.Children.Add(RigaAvviso(avviso));
        return pila;
    }

    /// <summary>
    /// Google o Discord: collegato o no, e il tasto per cambiarlo. Collegando si apre il browser; finché non si torna, il
    /// tasto annulla.
    /// </summary>
    Control RigaEsterno(AccountEsterno esterno, bool collegato, string? dettaglio)
    {
        var pezzi = new List<Control?>();
        if (esterno == AccountEsterno.Google) pezzi.Add(new LogoGoogle { Width = 14, Height = 14, VerticalAlignment = VerticalAlignment.Center });
        pezzi.Add(Testo(esterno == AccountEsterno.Google ? "Google" : "Discord", 13, Peso.Semi).Allinea(v: VerticalAlignment.Center));
        pezzi.Add(new Panel().Allarga());
        if (collegando == esterno)
        {
            pezzi.Add(Testo("Finish in your browser", 12.5, Peso.Medio, "Inchiostro2").Allinea(v: VerticalAlignment.Center));
            pezzi.Add(Pulsante("Cancel", () => collegamento?.Cancel()));
        }
        else
        {
            pezzi.Add(Testo(collegato ? dettaglio ?? "Connected" : "Not connected", 13, Peso.Medio, "Inchiostro2").Allinea(v: VerticalAlignment.Center));
            var tasto = Pulsante(collegato ? "Disconnect" : "Connect", () => CambiaEsterno(esterno, collegato));
            tasto.IsEnabled = collegando is null;
            pezzi.Add(tasto);
        }
        return FilaLarga(10, pezzi.ToArray());
    }

    void CambiaEsterno(AccountEsterno esterno, bool collegato)
    {
        avvisoCollega = null;
        if (collegato)
        {
            Lavori.Avvia(async () =>
            {
                try { await app.Servizi.Account.Scollega(esterno); } catch (Exception e) { avvisoCollega = e.Message; }
                await Dispatcher.UIThread.InvokeAsync(Disegna);
            });
            return;
        }
        collegando = esterno;
        collegamento = new CancellationTokenSource();
        var annulla = collegamento;
        Disegna();
        Lavori.Avvia(async () =>
        {
            try { await app.Servizi.Account.Collega(esterno, annulla.Token); }
            catch (OperationCanceledException) { }
            catch (Exception e) { avvisoCollega = e.Message; }
            collegando = null;
            await Dispatcher.UIThread.InvokeAsync(Disegna);
        });
    }

    static Control Dato(string titolo, string valore) =>
        FilaLarga(12, Testo(titolo, 13, Peso.Semi).Allarga(), new SelectableTextBlock
        {
            Text = valore, FontFamily = Tema.Jakarta, FontSize = 13, FontWeight = FontWeight.Medium, LineHeight = Math.Round(13 * 1.26),
        }.Colore(TextBlock.ForegroundProperty, "Inchiostro2"));

    /// <summary>Un pulsante quieto dentro una tessera: sul piano la pillola prende il colore del fondo.</summary>
    static Button Pulsante(string titolo, Action azione)
    {
        var t = Testo(titolo, 12.5, Peso.Grassetto);
        t.VerticalAlignment = VerticalAlignment.Center;
        var b = Premi(new Border { Height = 32, Padding = new Thickness(16, 0), CornerRadius = new CornerRadius(16), Child = t }.Fondo("Fondo"), azione);
        b.VerticalAlignment = VerticalAlignment.Center;
        return b;
    }

    // MARK: Aggiornamenti

    /// <summary>
    /// Solo nell'app installata dal Setup (sul Mac lo fa «Check for Updates…» nel menu): la versione, il controllo a
    /// mano e, quando la versione nuova è scaricata, «Restart to update».
    /// </summary>
    Control? SezioneAggiornamenti()
    {
        var a = Aggiornamenti.Comune;
        if (a.Stato == Aggiornamenti.Fase.Spenti) return null;
        var nuova = a.VersioneNuova ?? "";
        Control destra = a.Stato switch
        {
            Aggiornamenti.Fase.Cerca => Testo("Checking", 13, Peso.Medio, "Inchiostro2"),
            Aggiornamenti.Fase.Scarica => Testo($"Downloading {nuova}", 13, Peso.Medio, "Inchiostro2"),
            Aggiornamenti.Fase.Pronto => new Pillola("Restart to update", a.Riavvia),
            _ => Pulsante("Check for updates", () => Lavori.Avvia(() => a.CercaOra())),
        };
        destra.VerticalAlignment = VerticalAlignment.Center;
        var spiega = a.Stato switch
        {
            Aggiornamenti.Fase.Pronto => $"Version {nuova} is ready. It also installs the next time you open the app.",
            Aggiornamenti.Fase.Errore => "Couldn't check right now. It tries again in a few hours.",
            _ => "New versions download on their own and install the next time you open the app.",
        };
        return Tessera(10, TitoloTessera("Updates"),
            FilaLarga(12, Testo($"Version {Aggiornamenti.VersioneInstallata}", 13, Peso.Semi).Allinea(v: VerticalAlignment.Center).Allarga(), destra),
            Testo(spiega, 12, Peso.Medio, "Inchiostro2", righe: 3));
    }

    // MARK: Avanzate

    Control SezioneAvanzate()
    {
        var fila = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto"), ColumnSpacing = 8 };
        var campo = new Campo(global::App.Marchio.Server, Server, s => Server = s, fondo: "Fondo", altezza: 34);
        fila.Children.Add(campo);
        if (Server != global::App.Marchio.Server)
        {
            var reset = Pulsante("Reset", () => { Server = global::App.Marchio.Server; Disegna(); });
            Grid.SetColumn(reset, 1);
            fila.Children.Add(reset);
        }
        return Tessera(10, TitoloTessera("Advanced"), Pila(8, Testo("Server address", 13, Peso.Semi), fila));
    }
}
