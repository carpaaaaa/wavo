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
using static App.Design.Pezzi;
using static App.Design.PezziSociali;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>La jam: ascoltare insieme, con una coda sola. Si apre dalla barra del lettore, su una lastra.</summary>
public sealed class PannelloJam : UserControl
{
    readonly AppModel app;
    readonly Decorator contenuto = new() { Width = 340 - 32, Margin = new Thickness(16) };
    string codice = "";
    string? avviso;
    bool attesa, copiato, invita;
    IReadOnlyList<Persona> amici = [];

    public PannelloJam(AppModel app)
    {
        this.app = app;
        Content = new Lastra(contenuto, 22, galleggia: true);
        HorizontalAlignment = HorizontalAlignment.Right;
        Disegna();
        // il servizio della jam avvisa quando la stanza cambia (quello di prova sì; lo stato vero arriva dal server)
        if (app.Servizi.Jam is INotifyPropertyChanged stato) this.Osserva(stato, Disegna, nameof(IServizioJam.Stato));
        this.Osserva(app.Lettore, Disegna, nameof(Lettore.Corrente));
    }

    void Disegna() => contenuto.Child = app.Servizi.Jam.Stato is { } jam ? Dentro(jam) : Fuori();

    // MARK: Fuori da una jam

    Control Fuori()
    {
        var testa = Pila(3, Testo("Jam", 14, Peso.Grassetto), Testo("The same music at the same time, with a queue you fill together.", 12.5, Peso.Medio, "Inchiostro2", righe: 3));
        var avvia = new PillolaLarga("Start a jam", () => Fai(() => app.Servizi.Jam.Apri()), attesa: attesa);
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
        return Pila(14, testa, avvia, Filo(), entra);
    }

    // MARK: Dentro una jam

    Control Dentro(StatoJam jam)
    {
        // il codice, grande: si copia con un tocco
        var nomeJam = Testo(jam.SonoIlPadrone ? "Your jam" : $"{jam.Padrone.Nome}'s jam", 13, Peso.Semi, "Inchiostro2");
        var numero = Testo(jam.Codice, 28, Peso.Extra, stretto: 0.08).Cifre();
        Avalonia.Automation.AutomationProperties.SetName(numero, "Code " + string.Join(" ", jam.Codice.ToCharArray()));
        var copia = new PulsanteIcona(copiato ? "checkmark" : "doc.on.doc", copiato ? "Copied" : "Copy the code", () => Copia(jam.Codice),
                                      colore: copiato ? "AccentoTesto" : "Inchiostro2") { VerticalAlignment = VerticalAlignment.Center };
        var pila = Pila(16, FilaLarga(8, Pila(2, nomeJam, numero).Allarga(), copia), Persone(jam));
        if (jam.SonoIlPadrone)
            pila.Children.Add(Pila(10,
                new RigaInterruttore("Guests can add songs", null, jam.OspitiAggiungono, v => Lavori.Avvia(() => app.Servizi.Jam.Imposta(v, jam.OspitiControllano))),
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
            Quieto("Leave", () => { invita = false; Lavori.Avvia(() => app.Servizi.Jam.Esci()); }));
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

    /// <summary>Chi c'è: le foto in fila, e accanto al nome di chi ha aperto la jam una piccola corona.</summary>
    Control Persone(StatoJam jam)
    {
        var visibili = jam.Persone.Take(6).ToList();
        var altri = jam.Persone.Count - visibili.Count;
        var fila = Fila(6);
        foreach (var persona in visibili)
        {
            var padrone = persona.Id == jam.Padrone.Id;
            var colore = padrone ? "Inchiostro" : "Inchiostro2";
            var nome = Fila(2);
            if (padrone) nome.Children.Add(new Icona { Nome = "crown", Misura = 8, Peso = PesoIcona.Semi, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, colore));
            nome.Children.Add(Testo(persona.Amicizia == StatoAmicizia.Io ? "You" : persona.Nome, 10.5, Peso.Semi, colore));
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

    /// <summary>La coda condivisa: righe semplici, con la foto piccola di chi ha messo il brano.</summary>
    Control Coda(StatoJam jam)
    {
        Control? aggiungi = null;
        if (app.Lettore.Corrente is { } brano && (jam.SonoIlPadrone || jam.OspitiAggiungono))
            aggiungi = new PulsanteIcona("plus", "Add the song you're listening to", () => Fai(() => app.Servizi.Jam.Aggiungi([brano])), 12, 24) { VerticalAlignment = VerticalAlignment.Center };
        var testa = FilaLarga(8, Testo("In the queue", 13, Peso.Semi).Allinea(v: VerticalAlignment.Center).Allarga(), aggiungi);
        if (jam.Coda.Count == 0) return Pila(8, testa, Testo("Nothing yet. Add the first song.", 12.5, Peso.Medio, "Inchiostro2"));
        var righe = Pila(8);
        foreach (var voce in jam.Coda)
        {
            var pezzi = new List<Control?> { RigaBranoBreve(app.Rete, voce.Brano, 36, 6).Allarga() };
            if (jam.Corrente is { } c && c.Key == voce.Brano.Key) pezzi.Add(new Barre(true, "AccentoTesto") { VerticalAlignment = VerticalAlignment.Center });
            if (voce.AggiuntoDa is { } chi)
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
            try { await azione(); } catch (Exception e) { avviso = e.Message; }
            attesa = false;
            await Dispatcher.UIThread.InvokeAsync(Disegna);
        });
    }
}
