// Traduzione di apps/mac/Sources/App/Viste/VistaAmici.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using static App.Design.Pezzi;
using static App.Design.PezziSociali;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>Gli amici: chi sta ascoltando adesso, tutti gli altri, le richieste da sbrigare e il campo per aggiungerne.</summary>
public sealed class VistaAmici : PaginaCheScorre
{
    IReadOnlyList<AmicoInAscolto> inAscolto = [];
    IReadOnlyList<Persona> amici = [];
    IReadOnlyList<RichiestaAmicizia> richieste = [];
    Riservatezza riservatezza = new();
    string nome = "";
    /// <summary>Com'è andata l'ultima richiesta mandata dal campo: una frase, e se è andata bene.</summary>
    (string Testo, bool Bene)? esito;

    public VistaAmici(AppModel app) : base(app) => Lavori.Avvia(Carica);

    protected override Thickness Margini => new(Tema.Margine, 14, Tema.Margine, Tema.SottoLettore);

    protected override bool CambiaColonne(double prima, double adesso) => false;

    protected override Control Costruisci()
    {
        var grande = Pila(26);
        if (inAscolto.Count > 0) grande.Children.Add(Ascolto());
        grande.Children.Add(Tutti());
        var stretta = Pila(14, Condivisione(), Aggiungi());
        if (richieste.Count > 0) stretta.Children.Add(DaSbrigare());
        stretta.Width = 300;
        stretta.VerticalAlignment = VerticalAlignment.Top;
        return FilaLarga(22, grande.Allarga(), stretta);
    }

    // MARK: Colonna grande

    Control Ascolto()
    {
        var righe = Pila(2);
        foreach (var amico in inAscolto)
        {
            var a = amico;
            righe.Children.Add(RigaAmicoInAscolto(a, () => App.Vai(Pagina.Persona(a.Handle)), () => AscoltaCon(App, a)));
        }
        // le righe rientrano di 8: così la foto resta allineata al titolo anche con il fondo che compare al passaggio
        righe.Margin = new Thickness(-8, 0);
        return Pila(10, TitoloSezione("Listening now"), righe);
    }

    Control Tutti()
    {
        if (amici.Count == 0) return Pila(12, TitoloSezione("All friends"), Testo("No one yet. Add someone by their @name.", 13, Peso.Medio, "Inchiostro2"));
        var griglia = new GrigliaSchede { Colonne = 3, Spazio = 8, SpazioRighe = 8 };
        foreach (var amico in amici)
        {
            var a = amico;
            var tessera = TesseraAmico(a, () => App.Vai(Pagina.Persona(a.Handle)));
            var menu = new ContextMenu();
            var togli = new MenuItem { Header = "Remove friend" };
            togli.Click += (_, _) => Fai(() => App.Servizi.Sociale.RimuoviAmico(a.Id));
            menu.Items.Add(togli);
            tessera.ContextMenu = menu;
            griglia.Children.Add(tessera);
        }
        return Pila(12, TitoloSezione("All friends"), griglia);
    }

    /// <summary>Un amico che sta ascoltando: foto, nome, il brano, e un tasto per ascoltarlo anche tu.</summary>
    /// <summary>
    /// Il tasto play accanto a un amico che ascolta: prova a seguire la sua sessione («Listen along»); se adesso non si può
    /// (non lo permette, o ha appena smesso) suona il suo brano dall'inizio, come prima. Dentro una jam suona il brano.
    /// </summary>
    public static void AscoltaCon(AppModel app, AmicoInAscolto amico)
    {
        var brano = amico.Brano;
        var persona = new Persona { Id = amico.Id, Handle = amico.Handle, Nome = amico.Nome, Foto = amico.Foto, Colore = amico.Colore, Amicizia = StatoAmicizia.Amico };
        if (app.Lettore.Stanza is not null && !app.Ascolto.Attivo)
        {
            if (brano is not null) app.Lettore.Suona(brano);
            return;
        }
        Lavori.Avvia(async () =>
        {
            var seguito = false;
            try { seguito = await app.Ascolto.Inizia(persona); }
            catch (Exception) { }
            if (!seguito && brano is not null) await Avalonia.Threading.Dispatcher.UIThread.InvokeAsync(() => app.Lettore.Suona(brano));
        });
    }

    Control RigaAmicoInAscolto(AmicoInAscolto amico, Action apri, Action ascolta)
    {
        var nomeAmico = Testo(amico.Nome, 13, Peso.Semi);
        nomeAmico.Width = 84;
        nomeAmico.VerticalAlignment = VerticalAlignment.Center;
        var chi = Premi(Fila(12, new Avatar(App.Rete, amico.Foto, amico.Nome, 40, amico.Colore), nomeAmico), apri, $"{amico.Nome}, @{amico.Handle}");
        chi.RenderTransform = null;
        ToolTip.SetTip(chi, null);
        var pezzi = new List<Control?> { chi };
        if (amico.Brano is { } brano)
        {
            pezzi.Add(new Copertina(App.Rete, brano.Artwork?.Ridotta(120), 8, pixel: 108) { Width = 36, Height = 36 });
            var righe = DueRighe(brano.Title, brano.ArtistLine);
            righe.VerticalAlignment = VerticalAlignment.Center;
            pezzi.Add(righe.Allarga());
            pezzi.Add(amico.Suona ? new Barre(true, "AccentoTesto") { VerticalAlignment = VerticalAlignment.Center }
                                  : Testo("Paused", 12, Peso.Medio, "Inchiostro3").Allinea(v: VerticalAlignment.Center));
            var simbolo = new Icona { Nome = "play.fill", Misura = 11, Peso = PesoIcona.Semi, RenderTransform = new TranslateTransform(0.5, 0) }.Colore(Icona.ColoreProperty, "Fondo");
            var tasto = Premi(new Border { Width = 30, Height = 30, CornerRadius = new CornerRadius(15), Child = simbolo }.Fondo("Inchiostro"), ascolta, $"Listen along to {brano.Title}");
            ToolTip.SetTip(tasto, "Listen along");
            tasto.Margin = new Thickness(6, 0, 0, 0);
            tasto.VerticalAlignment = VerticalAlignment.Center;
            pezzi.Add(tasto);
        }
        var fila = FilaLarga(12, pezzi.ToArray());
        fila.Margin = new Thickness(8, 0);
        var fondo = new Border { CornerRadius = new CornerRadius(14), Opacity = 0 }.Fondo("Piano").Morbido();
        var riga = new Panel { Height = 56, Background = Brushes.Transparent, Children = { fondo, fila } };
        riga.PointerEntered += (_, _) => fondo.Opacity = 1;
        riga.PointerExited += (_, _) => fondo.Opacity = 0;
        return riga;
    }

    /// <summary>Un amico nella griglia: foto, nome e @nome. Angoli concentrici: 15 fuori, la foto tonda a 5 dal bordo.</summary>
    Button TesseraAmico(Persona persona, Action azione)
    {
        var righe = DueRighe(persona.Nome, "@" + persona.Handle);
        righe.VerticalAlignment = VerticalAlignment.Center;
        var fila = FilaLarga(11, new Avatar(App.Rete, persona.Foto, persona.Nome, 40, persona.Colore), righe.Allarga());
        fila.Margin = new Thickness(8, 8, 12, 8);
        var fondo = new Border { CornerRadius = new CornerRadius(15), Opacity = 0.86 }.Fondo("Piano").Morbido();
        var b = Premi(new Panel { Children = { fondo, fila } }, azione, $"{persona.Nome}, @{persona.Handle}");
        ToolTip.SetTip(b, null);
        b.PointerEntered += (_, _) => fondo.Opacity = 1;
        b.PointerExited += (_, _) => fondo.Opacity = 0.86;
        return b;
    }

    // MARK: Colonna stretta

    /// <summary>I due interruttori veloci: cosa vedono gli amici di quello che ascolto.</summary>
    Control Condivisione() => Tessera(14,
        new RigaInterruttore("Share what I listen to", "Friends see the current song", riservatezza.CondividiAscolto,
            v => { riservatezza = riservatezza with { CondividiAscolto = v }; Salva(); }),
        new RigaInterruttore("Private session", "For a while nothing shows or counts toward the leaderboard", riservatezza.SessionePrivata,
            v => { riservatezza = riservatezza with { SessionePrivata = v }; Salva(); }));

    Control Aggiungi()
    {
        Pillola? aggiungi = null;
        var campo = new Campo("name", nome, t => { nome = t; if (aggiungi is not null) aggiungi.IsEnabled = nome.Trim().Length > 0; }, prefisso: "@", fondo: "Fondo", altezza: 34, invio: Chiedi);
        aggiungi = new Pillola("Add", Chiedi) { IsEnabled = nome.Trim().Length > 0, VerticalAlignment = VerticalAlignment.Center };
        var pila = Pila(10, TitoloTessera("Add by @name"), FilaLarga(8, campo.Allarga(), aggiungi));
        if (esito is { } e)
            pila.Children.Add(e.Bene
                ? Fila(6, new Icona { Nome = "checkmark", Misura = 11, Peso = PesoIcona.Grassetto, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, "AccentoTesto"),
                       Testo(e.Testo, 12, Peso.Semi))
                : RigaAvviso(e.Testo));
        return new Border { Padding = new Thickness(18), CornerRadius = new CornerRadius(Tema.Raggio), Child = pila }.Fondo("Piano");
    }

    Control DaSbrigare()
    {
        var ricevute = richieste.Where(r => r.Ricevuta).ToList();
        var inviate = richieste.Where(r => !r.Ricevuta).ToList();
        var pila = Pila(12);
        if (ricevute.Count > 0)
        {
            pila.Children.Add(TitoloTessera("Want to add you"));
            foreach (var r in ricevute)
            {
                var richiesta = r;
                pila.Children.Add(RigaRichiesta(richiesta,
                    new PulsanteIcona("xmark", $"Decline {richiesta.Persona.Nome}", () => Fai(() => App.Servizi.Sociale.Rispondi(richiesta.Id, false)), 11) { VerticalAlignment = VerticalAlignment.Center },
                    new Pillola("Accept", () => Fai(() => App.Servizi.Sociale.Rispondi(richiesta.Id, true))) { VerticalAlignment = VerticalAlignment.Center }));
            }
        }
        if (inviate.Count > 0)
        {
            pila.Children.Add(TitoloTessera("Waiting for a reply").Margine(0, ricevute.Count == 0 ? 0 : 6, 0, 0));
            foreach (var r in inviate)
            {
                var richiesta = r;
                var annulla = PulsanteParole("Cancel", () => Fai(() => App.Servizi.Sociale.Annulla(richiesta.Id)));
                annulla.VerticalAlignment = VerticalAlignment.Center;
                Avalonia.Automation.AutomationProperties.SetName(annulla, $"Cancel the request to {richiesta.Persona.Nome}");
                pila.Children.Add(RigaRichiesta(richiesta, annulla));
            }
        }
        return new Border { Padding = new Thickness(18), CornerRadius = new CornerRadius(Tema.Raggio), Child = pila }.Fondo("Piano");
    }

    Control RigaRichiesta(RichiestaAmicizia richiesta, params Control[] azioni)
    {
        var p = richiesta.Persona;
        var righe = DueRighe(p.Nome, "@" + p.Handle);
        righe.VerticalAlignment = VerticalAlignment.Center;
        var chi = Premi(FilaLarga(10, new Avatar(App.Rete, p.Foto, p.Nome, 34, p.Colore), righe.Allarga()), () => App.Vai(Pagina.Persona(p.Handle)), $"{p.Nome}, @{p.Handle}");
        chi.RenderTransform = null;
        ToolTip.SetTip(chi, null);
        var tutto = new List<Control?> { chi.Allarga() };
        tutto.AddRange(azioni);
        return FilaLarga(10, tutto.ToArray());
    }

    // MARK: Azioni

    async Task Carica()
    {
        var sociale = App.Servizi.Sociale;
        IReadOnlyList<AmicoInAscolto> a = []; IReadOnlyList<Persona> b = []; IReadOnlyList<RichiestaAmicizia> c = []; Riservatezza? r = null;
        try { a = (await sociale.AmiciInAscolto()).Where(x => x.Brano is not null).ToList(); } catch { }
        try { b = await sociale.Amici(); } catch { }
        try { c = await sociale.Richieste(); } catch { }
        try { r = await sociale.Riservatezza(); } catch { }
        await Dispatcher.UIThread.InvokeAsync(() =>
        {
            inAscolto = a; amici = b; richieste = c;
            if (r is not null) riservatezza = r;
            Ricostruisci();
        });
    }

    void Salva()
    {
        var scelte = riservatezza;
        Lavori.Avvia(() => App.Servizi.Sociale.SalvaRiservatezza(scelte));
    }

    void Chiedi()
    {
        var scritto = nome.Trim();
        if (scritto.Length == 0) return;
        Lavori.Avvia(async () =>
        {
            try
            {
                await App.Servizi.Sociale.ChiediAmicizia(scritto);
                esito = ($"Request sent to @{scritto.Trim('@').ToLowerInvariant()}", true);
                nome = "";
            }
            catch (Exception e) { esito = (e.Message, false); }
            await Carica();
        });
    }

    void Fai(Func<Task> azione) => Lavori.Avvia(async () =>
    {
        try { await azione(); } catch { }
        await Carica();
    });
}
