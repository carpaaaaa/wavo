// Traduzione di apps/mac/Sources/App/Viste/VistaPersona.swift (MenuPillola sta in Design/ComponentiSociali.cs).
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using static App.Design.PezziSociali;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>Il profilo di un'altra persona: la stessa pagina del mio, con l'amicizia e l'invito alla jam al posto di «Modifica».</summary>
public sealed class VistaPersona : UserControl
{
    readonly AppModel app;
    readonly string handle;
    Profilo? profilo;
    string? avviso;
    bool invitato;

    public VistaPersona(AppModel app, string handle)
    {
        this.app = app;
        this.handle = handle;
        Lavori.Avvia(Carica);
        // il controllo periodico già in corso porta l'ascolto aggiornato degli amici: il profilo aperto lo segue (la
        // scheda si rifà da sola, qui si tiene la copia giusta per quando la pagina si ridisegna)
        this.Osserva(app, () => { if (profilo is { } p) profilo = p.Aggiorna(app.Amici); }, nameof(AppModel.Amici));
    }

    void Disegna()
    {
        if (profilo is { } p)
        {
            Content = new PaginaProfilo(app, p, () => Azioni(p));
        }
        else if (avviso is not null)
        {
            var pila = Pila(6, Testo("@" + handle, 21, Peso.Grassetto, stretto: -0.02), Testo(avviso, 13, Peso.Medio, "Inchiostro2"));
            foreach (var c in pila.Children) c.HorizontalAlignment = HorizontalAlignment.Center;
            pila.HorizontalAlignment = HorizontalAlignment.Center;
            pila.VerticalAlignment = VerticalAlignment.Center;
            Content = pila;
        }
        else Content = null;
    }

    Control Azioni(Profilo p)
    {
        if (p.Amicizia == StatoAmicizia.Io) return PillolaScheda("Edit profile", () => app.Foglio = Foglio.ModificaProfilo, piena: true);
        var fila = Fila(8, Amicizia(p));
        if (app.Servizi.Jam.Stato is not null)
        {
            var invita = PillolaScheda(invitato ? "Invited" : "Invite to jam", () => Invita(p));
            invita.IsEnabled = !invitato;
            fila.Children.Add(invita);
        }
        fila.HorizontalAlignment = HorizontalAlignment.Center;
        return avviso is null ? fila : Pila(8, fila, RigaAvviso(avviso, centrato: true));
    }

    /// <summary>Il pulsante dell'amicizia: cambia con quello che siamo l'uno per l'altro.</summary>
    Control? Amicizia(Profilo p) => p.Amicizia switch
    {
        StatoAmicizia.Nessuno => PillolaScheda("Add friend", () => Fai(() => app.Servizi.Sociale.ChiediAmicizia(p.Handle)), piena: true),
        StatoAmicizia.RichiestaRicevuta => PillolaScheda("Accept", () => Fai(() => app.Servizi.Sociale.Rispondi(p.Id, true)), piena: true),
        StatoAmicizia.RichiestaInviata => MenuPillola("Request sent", [new VoceMenu("Cancel request", () => Fai(() => app.Servizi.Sociale.Annulla(p.Id)))]),
        StatoAmicizia.Amico => MenuPillola("Friends", [new VoceMenu("Remove friend", () => Fai(() => app.Servizi.Sociale.RimuoviAmico(p.Id)), Distruttiva: true)], icona: "checkmark"),
        _ => null,
    };

    async Task Carica()
    {
        try
        {
            var letto = await app.Servizi.Sociale.Profilo(handle);
            await Dispatcher.UIThread.InvokeAsync(() => { profilo = letto; Disegna(); });
        }
        catch (Exception e)
        {
            await Dispatcher.UIThread.InvokeAsync(() => { avviso = e.Message; Disegna(); });
        }
    }

    /// <summary>Fa una cosa sul servizio e rilegge il profilo, così il pulsante dice subito com'è andata.</summary>
    void Fai(Func<Task> azione) => Lavori.Avvia(async () =>
    {
        try { await azione(); avviso = null; }
        catch (Exception e) { avviso = e.Message; }
        try { profilo = await app.Servizi.Sociale.Profilo(handle); } catch { }
        await Dispatcher.UIThread.InvokeAsync(Disegna);
    });

    void Invita(Profilo p) => Lavori.Avvia(async () =>
    {
        try { await app.Servizi.Jam.Invita([p.Id]); invitato = true; }
        catch (Exception e) { avviso = e.Message; }
        await Dispatcher.UIThread.InvokeAsync(Disegna);
    });
}
