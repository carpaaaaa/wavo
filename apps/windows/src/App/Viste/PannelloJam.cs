// Traduzione di apps/mac/Sources/App/Viste/PannelloJam.swift.
using System.ComponentModel;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input.Platform;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using PlayerCloud;
using static App.Design.Pezzi;
using static App.Design.PezziSociali;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>La jam: ascoltare insieme, con una coda sola. Si apre dalla barra del lettore, su una lastra.</summary>
public sealed class PannelloJam : UserControl
{
    /// <summary>La pagina di Buy Me a Coffee: lì ci si abbona o si offre un caffè una volta sola.</summary>
    static readonly Uri PaginaSostenitori = new("https://buymeacoffee.com/charstudio");

    readonly AppModel app;
    readonly Decorator contenuto = new() { Width = 340 - 32, Margin = new Thickness(16) };
    string codice = "";
    string? avviso;
    bool attesa, copiato, invita, cambiaAnnuncio;
    IReadOnlyList<Persona> amici = [];
    /// <summary>Titolo, riga e pubblica scritti nei campi (all'avvio o con la matita).</summary>
    AnnuncioStanza annuncio = new();
    /// <summary>Vero se posso dare un titolo alla stanza e metterla in «Rooms for you»: viene con qualsiasi sostegno.</summary>
    bool puoAnnunciare;

    public PannelloJam(AppModel app)
    {
        this.app = app;
        Content = new Lastra(contenuto, 22, galleggia: true);
        HorizontalAlignment = HorizontalAlignment.Right;
        Disegna();
        // il servizio della jam avvisa quando la stanza cambia, e quando la stanza rifiuta un comando
        if (app.Servizi.Jam is INotifyPropertyChanged stato)
        {
            this.Osserva(stato, Disegna, nameof(IServizioJam.Stato));
            this.Osserva(stato, Rifiutato, nameof(IServizioJam.Rifiuto));
        }
        // il brano in corso serve solo dentro una jam (il «+» della coda): fuori, ridisegnare toglieva il fuoco al codice
        this.Osserva(app.Lettore, () => { if (app.Servizi.Jam.Stato is not null) Disegna(); }, nameof(Lettore.Corrente));
        Lavori.Avvia(async () =>
        {
            var puo = await app.Servizi.Jam.PuoAnnunciare();
            await Dispatcher.UIThread.InvokeAsync(() =>
            {
                if (puo == puoAnnunciare) return;
                puoAnnunciare = puo;
                Disegna();
            });
        });
    }

    void Disegna() => contenuto.Child = app.Servizi.Jam.Stato is { } jam ? Dentro(jam) : Fuori();

    /// <summary>Un comando che la stanza non ha preso: si dice sotto, per qualche secondo.</summary>
    void Rifiutato()
    {
        if (app.Servizi.Jam.Rifiuto is not { } testo) return;
        // non si consuma: la stessa frase la mostra anche la barra del lettore, e la stanza la toglie da sola dopo poco
        avviso = testo;
        Disegna();
        DispatcherTimer.RunOnce(() => { if (avviso == testo) { avviso = null; Disegna(); } }, TimeSpan.FromSeconds(4));
    }

    // MARK: Fuori da una jam

    Control Fuori()
    {
        var testa = Pila(3, Testo("Jam", 14, Peso.Grassetto), Testo("The same music at the same time, with a queue you fill together.", 12.5, Peso.Medio, "Inchiostro2", righe: 3));
        var pila = Pila(14, testa);
        if (puoAnnunciare)
        {
            // titolo, una riga e se compare nei consigliati degli altri
            pila.Children.Add(CampiAnnuncio());
            var voluto = annuncio;
            pila.Children.Add(new PillolaLarga(annuncio.Vuoto ? "Start a jam" : "Start room", () => Fai(() => app.Servizi.Jam.Apri(voluto)), attesa: attesa));
        }
        else
        {
            pila.Children.Add(new PillolaLarga("Start a jam", () => Fai(() => app.Servizi.Jam.Apri()), attesa: attesa));
            pila.Children.Add(InvitoSostenitori("Name your room and show it in Rooms for you. Any support unlocks it, even a single coffee."));
        }
        Button? unisciti = null;
        var campo = new Campo("Six characters", codice, t =>
        {
            // il codice è di sei lettere o cifre, maiuscole
            var pulito = new string(t.ToUpperInvariant().Where(char.IsLetterOrDigit).Take(6).ToArray());
            codice = pulito;
            if (unisciti is not null) { unisciti.IsEnabled = codice.Length == 6; unisciti.Opacity = codice.Length == 6 ? 1 : 0.5; }
        }, fondo: "Filo", altezza: 34, invio: Entra);
        campo.Casella.TextChanged += (_, _) =>
        {
            var pulito = new string((campo.Casella.Text ?? "").ToUpperInvariant().Where(char.IsLetterOrDigit).Take(6).ToArray());
            if (pulito != campo.Casella.Text) { campo.Casella.Text = pulito; campo.Casella.CaretIndex = pulito.Length; }
        };
        unisciti = Quieto("Join", Entra, 34, 16);
        unisciti.IsEnabled = codice.Length == 6;
        unisciti.Opacity = codice.Length == 6 ? 1 : 0.5;
        var entra = Pila(8, Testo("Join with a code", 13, Peso.Semi), FilaLarga(8, campo.Allarga(), unisciti));
        if (avviso is not null) entra.Children.Add(RigaAvviso(avviso));
        pila.Children.Add(Filo());
        pila.Children.Add(entra);
        return pila;
    }

    /// <summary>Titolo, una riga e «Show in Rooms for you» (solo con un titolo). Al massimo 40 e 80 code point, come li conta il server.</summary>
    Control CampiAnnuncio()
    {
        RigaInterruttore? pubblica = null;
        void Pubblica()
        {
            if (pubblica is null) return;
            var senzaTitolo = annuncio.Titolo.Trim().Length == 0;
            pubblica.IsEnabled = !senzaTitolo;
            pubblica.Opacity = senzaTitolo ? 0.55 : 1;
        }
        var titolo = new Campo("Late night synths", annuncio.Titolo, t =>
        {
            var pulito = JamListing.Clipped(t.Replace('\n', ' '), AnnuncioStanza.MassimoTitolo);
            annuncio = annuncio with { Titolo = pulito, Pubblica = annuncio.Pubblica && pulito.Trim().Length > 0 };
            Pubblica();
        }, fondo: "Filo", altezza: 34);
        titolo.Casella.MaxLength = AnnuncioStanza.MassimoTitolo * 2;
        var riga = new Campo("Optional", annuncio.Riga, t =>
            annuncio = annuncio with { Riga = JamListing.Clipped(t.Replace('\n', ' '), AnnuncioStanza.MassimoRiga) }, fondo: "Filo", altezza: 34);
        riga.Casella.MaxLength = AnnuncioStanza.MassimoRiga * 2;
        pubblica = new RigaInterruttore("Show in Rooms for you", "Anyone can join. People into similar music see it first",
                                        annuncio.Pubblica, v => annuncio = annuncio with { Pubblica = v && annuncio.Titolo.Trim().Length > 0 });
        Pubblica();
        var etichettaRiga = Testo("A line about it", 12, Peso.Semi, "Inchiostro2");
        etichettaRiga.Margin = new Thickness(0, 2, 0, 0);
        pubblica.Margin = new Thickness(0, 4, 0, 0);
        return Pila(8, Testo("Title", 12, Peso.Semi, "Inchiostro2"), titolo, etichettaRiga, riga, pubblica);
    }

    /// <summary>La riga che apre Buy Me a Coffee: le stanze pubbliche vengono con qualsiasi sostegno, anche un caffè solo.</summary>
    Control InvitoSostenitori(string testo)
    {
        var t = Testo(testo, 12, Peso.Medio, "Inchiostro2", righe: 3);
        t.VerticalAlignment = VerticalAlignment.Center;
        var cartellino = new Border { Padding = new Thickness(8, 3), CornerRadius = new CornerRadius(9), Child = Testo("Supporters", 11, Peso.Semi, "AccentoTesto") }
            .Fondo("Velo8");
        cartellino.VerticalAlignment = VerticalAlignment.Center;
        var b = Premi(FilaLarga(8, t.Allarga(), cartellino), () => _ = TopLevel.GetTopLevel(this)?.Launcher.LaunchUriAsync(PaginaSostenitori),
                      "Public rooms come with any support, even a single coffee: opens Buy Me a Coffee");
        b.RenderTransform = null;
        b.HorizontalAlignment = HorizontalAlignment.Stretch;
        return b;
    }

    // MARK: Dentro una jam

    Control Dentro(StatoJam jam)
    {
        // il titolo della stanza (o «di chi è»), e il codice grande: si copia con un tocco
        var titolo = jam.Annuncio.Titolo.Trim();
        var nomeJam = Testo(titolo.Length > 0 ? titolo : jam.SonoIlPadrone ? "Your jam" : $"{jam.Padrone.Nome}'s jam", 13, Peso.Semi,
                            titolo.Length > 0 ? "Inchiostro" : "Inchiostro2");
        var numero = Testo(jam.Codice, 28, Peso.Extra, stretto: 0.08).Cifre();
        Avalonia.Automation.AutomationProperties.SetName(numero, "Code " + string.Join(" ", jam.Codice.ToCharArray()));
        var tastiTesta = Fila(0);
        // chi ospita e ha il diritto può dare o cambiare titolo, riga e pubblica; chi ospita senza (stanza ereditata,
        // diritto perso) la vede solo se c'è qualcosa da togliere, e può solo togliere
        if (jam.SonoIlPadrone && (puoAnnunciare || HaAnnuncio(jam)))
            tastiTesta.Children.Add(new PulsanteIcona(cambiaAnnuncio ? "xmark" : "pencil", cambiaAnnuncio ? "Close" : puoAnnunciare ? "Name the room" : "Room title and listing", () =>
            {
                cambiaAnnuncio = !cambiaAnnuncio;
                if (cambiaAnnuncio) annuncio = jam.Annuncio;
                Disegna();
            }));
        tastiTesta.Children.Add(new PulsanteIcona(copiato ? "checkmark" : "doc.on.doc", copiato ? "Copied" : "Copy the code", () => Copia(jam.Codice),
                                                  colore: copiato ? "AccentoTesto" : "Inchiostro2"));
        tastiTesta.VerticalAlignment = VerticalAlignment.Center;
        var testa = Pila(2, nomeJam, numero);
        var pila = Pila(16, FilaLarga(8, testa.Allarga(), tastiTesta));
        var sotto = Pila(4);
        if (jam.Annuncio.Riga.Length > 0 && !cambiaAnnuncio) sotto.Children.Add(Testo(jam.Annuncio.Riga, 12.5, Peso.Medio, "Inchiostro2", righe: 3));
        if (jam.Annuncio.Pubblica && !cambiaAnnuncio)
            sotto.Children.Add(Fila(6, new Icona { Nome = "globe", Misura = 11, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, "Inchiostro2"),
                                    Testo("Shown in Rooms for you", 12, Peso.Semi, "Inchiostro2")));
        if (sotto.Children.Count > 0) { sotto.Margin = new Thickness(0, -8, 0, 0); pila.Children.Add(sotto); }
        if (cambiaAnnuncio && puoAnnunciare)
        {
            var salva = Quieto("Save", () =>
            {
                var voluto = annuncio;
                Fai(async () =>
                {
                    await app.Servizi.Jam.ImpostaAnnuncio(voluto);
                    cambiaAnnuncio = false;
                });
            });
            salva.HorizontalAlignment = HorizontalAlignment.Right;
            pila.Children.Add(Pila(10, CampiAnnuncio(), salva));
        }
        else if (cambiaAnnuncio) pila.Children.Add(SoloTogliere(jam));
        pila.Children.Add(Persone(jam));
        if (jam.SonoIlPadrone)
            pila.Children.Add(Pila(10,
                new RigaInterruttore("Guests can add songs", null, jam.OspitiAggiungono, v => Lavori.Avvia(() => app.Servizi.Jam.Imposta(v, jam.OspitiControllano))),
                // entrano tutti, ma aggiungono solo gli amici di chi ospita: vale solo se gli ospiti possono aggiungere
                SoloSe(new RigaInterruttore("Only friends add songs", "Anyone with the code can still join and listen", jam.SoloAmiciAggiungono,
                    v => Lavori.Avvia(() => app.Servizi.Jam.ImpostaSoloAmici(v))), jam.OspitiAggiungono),
                new RigaInterruttore("Guests can control the music", null, jam.OspitiControllano, v => Lavori.Avvia(() => app.Servizi.Jam.Imposta(jam.OspitiAggiungono, v)))));
        pila.Children.Add(Filo());
        pila.Children.Add(invita ? Inviti(jam) : Coda(jam));
        if (avviso is not null) pila.Children.Add(RigaAvviso(avviso));
        var tasti = Fila(8,
            Quieto(invita ? "Back to queue" : "Invite friends", () =>
            {
                invita = !invita;
                if (invita && amici.Count == 0) Lavori.Avvia(async () =>
                {
                    IReadOnlyList<Persona> letti = [];
                    try { letti = await app.Servizi.Sociale.Amici(); } catch { }
                    await Dispatcher.UIThread.InvokeAsync(() => { amici = letti; Disegna(); });
                });
                Disegna();
            }),
            Quieto("Leave", () => { invita = false; cambiaAnnuncio = false; Lavori.Avvia(() => app.Servizi.Jam.Esci()); }));
        if (jam.SonoIlPadrone && jam.Persone.Count > 1)
        {
            var nota = Testo("The jam goes on with the others", 12, Peso.Medio, "Inchiostro2", righe: 2);
            nota.Margin = new Thickness(2, 0, 0, 0);
            nota.MaxWidth = 130;
            nota.VerticalAlignment = VerticalAlignment.Center;
            tasti.Children.Add(nota);
        }
        pila.Children.Add(tasti);
        return pila;
    }

    /// <summary>Vero se la stanza ha un titolo, una riga o sta in «Rooms for you»: qualcosa che chi ospita può togliere.</summary>
    static bool HaAnnuncio(StatoJam jam) => jam.Annuncio.Titolo.Trim().Length > 0 || jam.Annuncio.Riga.Length > 0 || jam.Annuncio.Pubblica;

    /// <summary>
    /// Per chi ospita senza il diritto una stanza col titolo o pubblica (l'ha ereditata, o ha perso il diritto): si può solo
    /// togliere, che il server permette sempre. «Show in Rooms for you» si spegne e basta; «Clear» toglie tutto insieme.
    /// </summary>
    Control SoloTogliere(StatoJam jam)
    {
        var pila = Pila(10);
        if (jam.Annuncio.Pubblica)
            pila.Children.Add(new RigaInterruttore("Show in Rooms for you", "Only supporters can turn it back on", true, acceso =>
            {
                if (acceso) return;
                var voluto = jam.Annuncio with { Pubblica = false };
                Fai(() => app.Servizi.Jam.ImpostaAnnuncio(voluto));
            }));
        if (jam.Annuncio.Titolo.Trim().Length > 0 || jam.Annuncio.Riga.Length > 0)
            pila.Children.Add(FilaLarga(8, Testo("Title and line", 13, Peso.Semi).Allinea(v: VerticalAlignment.Center).Allarga(),
                                        Quieto("Clear", () => Fai(async () => { await app.Servizi.Jam.ImpostaAnnuncio(new AnnuncioStanza()); cambiaAnnuncio = false; }))));
        pila.Children.Add(InvitoSostenitori("A new title or listing comes with any support"));
        return pila;
    }

    /// <summary>Chi c'è: le foto in fila, e accanto al nome di chi ha aperto la jam una piccola corona. Sei se ci stanno tutte; se no cinque e il «+N».</summary>
    Control Persone(StatoJam jam)
    {
        var visibili = jam.Persone.Take(jam.Persone.Count > 6 ? 5 : 6).ToList();
        var altri = jam.Persone.Count - visibili.Count;
        var fila = Fila(6);
        foreach (var persona in visibili)
        {
            var padrone = persona.Id == jam.Padrone.Id;
            var colore = padrone ? "Inchiostro" : "Inchiostro2";
            var nome = Fila(2);
            if (padrone) nome.Children.Add(new Icona { Nome = "crown", Misura = 8, Peso = PesoIcona.Semi, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, colore));
            var t = Testo(persona.Amicizia == StatoAmicizia.Io ? "You" : persona.Nome, 10.5, Peso.Semi, colore);
            t.MaxWidth = padrone ? 36 : 46;
            t.TextTrimming = TextTrimming.CharacterEllipsis;
            nome.Children.Add(t);
            nome.HorizontalAlignment = HorizontalAlignment.Center;
            var avatar = new Avatar(app.Rete, persona.Foto, persona.Nome, 34, persona.Colore) { HorizontalAlignment = HorizontalAlignment.Center };
            var cella = Pila(5, avatar, nome);
            cella.Width = 46;
            Avalonia.Automation.AutomationProperties.SetName(cella, persona.Nome + (padrone ? ", started the jam" : ""));
            fila.Children.Add(cella);
        }
        if (altri > 0)
        {
            var piu = Testo($"+{altri}", 12, Peso.Semi, "Inchiostro2").Cifre();
            piu.HorizontalAlignment = HorizontalAlignment.Center;
            piu.VerticalAlignment = VerticalAlignment.Center;
            fila.Children.Add(new Border { Width = 34, Height = 34, CornerRadius = new CornerRadius(17), Child = piu, VerticalAlignment = VerticalAlignment.Top }.Fondo("Filo"));
        }
        return fila;
    }

    /// <summary>Un comando che vale solo se un altro è acceso: spento si vede più chiaro e non si tocca.</summary>
    static Control SoloSe(Control comando, bool acceso)
    {
        comando.IsEnabled = acceso;
        comando.Opacity = acceso ? 1 : 0.45;
        return comando;
    }

    /// <summary>La coda condivisa: righe semplici, con la foto piccola di chi ha messo il brano (o «Autoplay»).</summary>
    Control Coda(StatoJam jam)
    {
        Control? aggiungi = null;
        if (app.Lettore.Corrente is { } brano && jam.PossoAggiungere)
            aggiungi = new PulsanteIcona("plus", "Add the song you're listening to", () => Fai(() => app.Servizi.Jam.Aggiungi([brano])), 12, 24) { VerticalAlignment = VerticalAlignment.Center };
        var testa = FilaLarga(8, Testo("In the queue", 13, Peso.Semi).Allinea(v: VerticalAlignment.Center).Allarga(), aggiungi);
        if (jam.Coda.Count == 0) return Pila(8, testa, Testo("Nothing yet. Add the first song.", 12.5, Peso.Medio, "Inchiostro2"));
        var righe = Pila(8);
        foreach (var voce in jam.Coda)
        {
            var pezzi = new List<Control?> { RigaBranoBreve(app.Rete, voce.Brano, 36, 6).Allarga() };
            if (jam.Corrente is { } c && c.Key == voce.Brano.Key) pezzi.Add(new Barre(true, "AccentoTesto") { VerticalAlignment = VerticalAlignment.Center });
            if (voce.Automatico)
            {
                // messo dalla riproduzione automatica della stanza, non da una persona
                var segno = Testo("Autoplay", 10.5, Peso.Semi, "Inchiostro3");
                segno.VerticalAlignment = VerticalAlignment.Center;
                ToolTip.SetTip(segno, "Added by Autoplay");
                pezzi.Add(segno);
            }
            else if (voce.AggiuntoDa is { } chi)
            {
                var a = new Avatar(app.Rete, chi.Foto, chi.Nome, 20, chi.Colore) { VerticalAlignment = VerticalAlignment.Center };
                ToolTip.SetTip(a, $"Added by {chi.Nome}");
                pezzi.Add(a);
            }
            righe.Children.Add(FilaLarga(8, pezzi.ToArray()));
        }
        // quattro righe e mezza: la quinta si affaccia e dice che la coda continua
        var scorre = new ScrollViewer { Content = righe, MaxHeight = 190, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden };
        return Pila(8, testa, scorre);
    }

    Control Inviti(StatoJam jam)
    {
        var righe = Pila(8);
        foreach (var amico in amici.Where(a => jam.Persone.All(p => p.Id != a.Id)))
        {
            var a = amico;
            var invitato = jam.Invitati.Contains(a.Id);
            var t = Testo(invitato ? "Invited" : "Invite", 12, Peso.Grassetto, invitato ? "Inchiostro2" : "SopraAccento");
            t.VerticalAlignment = VerticalAlignment.Center;
            var tasto = Premi(new Border { Height = 28, Padding = new Thickness(12, 0), CornerRadius = new CornerRadius(14), Child = t }.Fondo(invitato ? "Filo" : "Accento"),
                              () => Fai(() => app.Servizi.Jam.Invita([a.Id])), invitato ? $"{a.Nome} has been invited" : $"Invite {a.Nome}");
            ToolTip.SetTip(tasto, null);
            tasto.IsEnabled = !invitato;
            tasto.VerticalAlignment = VerticalAlignment.Center;
            var righeNome = DueRighe(a.Nome, "@" + a.Handle);
            righeNome.VerticalAlignment = VerticalAlignment.Center;
            righe.Children.Add(FilaLarga(10, new Avatar(app.Rete, a.Foto, a.Nome, 34, a.Colore), righeNome.Allarga(), tasto));
        }
        var scorre = new ScrollViewer { Content = righe, MaxHeight = 176, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden };
        return Pila(8, Testo("Invite friends", 13, Peso.Semi), scorre);
    }

    /// <summary>Un pulsante quieto sulla lastra.</summary>
    static Button Quieto(string titolo, Action azione, double altezza = 32, double lato = 14)
    {
        var t = Testo(titolo, 12.5, Peso.Grassetto);
        t.VerticalAlignment = VerticalAlignment.Center;
        var b = Premi(new Border { Height = altezza, Padding = new Thickness(lato, 0), CornerRadius = new CornerRadius(altezza / 2), Child = t }.Fondo("Filo"), azione);
        b.VerticalAlignment = VerticalAlignment.Center;
        return b;
    }

    // MARK: Azioni

    void Entra()
    {
        if (codice.Length != 6) return;
        var c = codice;
        Fai(() => app.Servizi.Jam.Entra(c));
    }

    void Copia(string testo)
    {
        _ = TopLevel.GetTopLevel(this)?.Clipboard?.SetTextAsync(testo);
        copiato = true;
        Disegna();
        DispatcherTimer.RunOnce(() => { copiato = false; Disegna(); }, TimeSpan.FromSeconds(1.6));
    }

    void Fai(Func<Task> azione)
    {
        if (attesa) return;
        attesa = true;
        avviso = null;
        Disegna();
        Lavori.Avvia(async () =>
        {
            try { await azione(); }
            catch (Exception e) { avviso = e is Avviso or StanzaChiusa ? e.Message : TestiJam.Frase(e); }
            attesa = false;
            await Dispatcher.UIThread.InvokeAsync(Disegna);
        });
    }
}
