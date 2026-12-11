// Traduzione di apps/mac/Sources/App/Viste/SceltaBrani.swift.
//
// Più brani scelti insieme in una lista, per fare una cosa sola su tutti: Ctrl-clic ne aggiunge o ne toglie uno,
// Maiusc-clic prende tutti quelli fra l'ultimo scelto e questo. Il clic semplice (e Esc) lascia la scelta. Col destro su
// una riga scelta il menu vale per tutte; su una riga non scelta resta quello del brano solo.
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using App.Stato;
using PlayerModels;

namespace App.Viste;

/// <summary>Le righe scelte di una lista. Ogni pagina ha la sua: si perde cambiando pagina.</summary>
public sealed class SelezioneBrani
{
    /// <summary>Una riga: <c>Id</c> distingue anche la stessa canzone messa due volte in una playlist.</summary>
    public sealed record Voce(string Id, Track Brano);

    /// <summary>Le righe della lista nell'ordine in cui si vedono: le rimette la pagina quando costruisce la lista.</summary>
    public IReadOnlyList<Voce> Elenco { get; set; } = [];
    /// <summary>Toglie dalla playlist le righe con questi id, se la lista lo permette (una playlist mia).</summary>
    public Action<IReadOnlyList<string>>? Togli { get; set; }
    /// <summary>La scelta è cambiata: le righe ridisegnano il fondo.</summary>
    public event Action? Cambiata;

    readonly HashSet<string> scelti = [];
    /// <summary>Da dove parte il Maiusc-clic: l'ultima riga toccata con Ctrl o con Maiusc.</summary>
    string? ancora;

    public bool Contiene(string id) => scelti.Contains(id);
    public bool Vuota => scelti.Count == 0;
    /// <summary>Le righe scelte che ci sono ancora, nell'ordine della lista.</summary>
    public IReadOnlyList<Voce> Voci => Elenco.Where(v => scelti.Contains(v.Id)).ToList();
    public IReadOnlyList<Track> Brani => Voci.Select(v => v.Brano).ToList();
    /// <summary>Vero se il menu di questa riga vale per più brani.</summary>
    public bool Vale(string id) => scelti.Contains(id) && Voci.Count > 1;

    /// <summary>Ctrl-clic: la riga entra o esce dalla scelta.</summary>
    public void Alterna(string id)
    {
        if (!scelti.Remove(id)) scelti.Add(id);
        ancora = id;
        Cambiata?.Invoke();
    }

    /// <summary>Maiusc-clic: tutte le righe fra l'ancora e questa (comprese). Senza ancora, solo questa.</summary>
    public void Estendi(string id)
    {
        var da = ancora is null ? -1 : Elenco.ToList().FindIndex(v => v.Id == ancora);
        var a = Elenco.ToList().FindIndex(v => v.Id == id);
        scelti.Clear();
        if (da < 0 || a < 0) { scelti.Add(id); ancora = id; }
        else foreach (var v in Elenco.Skip(Math.Min(da, a)).Take(Math.Abs(a - da) + 1)) scelti.Add(v.Id);
        Cambiata?.Invoke();
    }

    public void Svuota()
    {
        if (scelti.Count == 0) return;
        scelti.Clear();
        ancora = null;
        Cambiata?.Invoke();
    }

    /// <summary>Il clic arrivato su una riga: Ctrl e Maiusc cambiano la scelta, il clic semplice la lascia.</summary>
    public void Clic(string id, KeyModifiers tasti)
    {
        if (tasti.HasFlag(KeyModifiers.Shift)) Estendi(id);
        // Cmd conta come Ctrl quando l'app gira sul Mac (per provarla)
        else if (tasti.HasFlag(KeyModifiers.Control) || tasti.HasFlag(KeyModifiers.Meta)) Alterna(id);
        else Svuota();
    }

    /// <summary>Esc, ovunque sia il fuoco nella finestra, lascia la scelta di questa pagina finché la pagina è in vista.</summary>
    public void EscDa(Control pagina)
    {
        TopLevel? finestra = null;
        void Tasto(object? _, KeyEventArgs e)
        {
            if (e.Key != Key.Escape || Vuota) return;
            Svuota();
            e.Handled = true;
        }
        pagina.AttachedToVisualTree += (_, _) =>
        {
            finestra = TopLevel.GetTopLevel(pagina);
            finestra?.AddHandler(InputElement.KeyDownEvent, Tasto, RoutingStrategies.Tunnel);
        };
        pagina.DetachedFromVisualTree += (_, _) => { finestra?.RemoveHandler(InputElement.KeyDownEvent, Tasto); finestra = null; };
    }
}

/// <summary>Il menu di più brani scelti insieme: le stesse voci del brano solo, per tutti (vedi MenuBrano in AggiungiBrano.cs).</summary>
public static class MenuBrani
{
    public static void Riempi(ContextMenu menu, AppModel app, SelezioneBrani selezione)
    {
        MenuItem Voce(string testo, Action azione, bool attiva = true)
        {
            var v = new MenuItem { Header = testo, IsEnabled = attiva };
            v.Click += (_, _) => azione();
            return v;
        }
        var brani = selezione.Brani;
        var aggiungi = new MenuItem { Header = "Add to playlist" };
        var liste = app.Scaffale.Modificabili(app.Servizi.Account.Account?.Id);
        foreach (var lista in liste)
        {
            // quelli che ci sono già non entrano una seconda volta; se ci sono tutti la playlist è segnata
            var nuovi = brani.Where(b => !Scaffale.Contiene(b, lista)).ToList();
            if (nuovi.Count == 0) aggiungi.Items.Add(new MenuItem { Header = $"{lista.Titolo}  ✓", IsEnabled = false });
            else aggiungi.Items.Add(Voce(lista.Titolo, () => app.Scaffale.Aggiungi(nuovi, lista.Id)));
        }
        if (liste.Count > 0) aggiungi.Items.Add(new Separator());
        aggiungi.Items.Add(Voce("New playlist…", () => app.Foglio = Foglio.NuovaPlaylistCon(brani)));
        var piacciono = brani.All(b => app.Lettore.Preferiti.Contains(b.Key));
        menu.Items.Clear();
        menu.Items.Add(Voce($"Play {brani.Count} songs", () => app.Lettore.Suona(brani[0], brani)));
        // dopo quello in corso, nell'ordine della lista: messi uno dopo l'altro a partire dall'ultimo
        menu.Items.Add(Voce("Play next", () => { foreach (var b in brani.Reverse()) app.Lettore.RiproduciDopo(b); }));
        // in coda escono nell'ordine in cui si aggiungono
        menu.Items.Add(Voce("Add to queue", () => { foreach (var b in brani) app.Lettore.Accoda(b); }));
        menu.Items.Add(aggiungi);
        menu.Items.Add(new Separator());
        // il cuore va a tutti: a quelli che non l'hanno, o via da tutti se ce l'hanno già tutti
        menu.Items.Add(Voce(piacciono ? "Unlike" : "Like", () =>
        {
            foreach (var b in brani.Where(b => app.Lettore.Preferiti.Contains(b.Key) == piacciono)) app.Scaffale.AlternaPreferito(b);
        }));
        if (selezione.Togli is { } togli)
        {
            menu.Items.Add(new Separator());
            menu.Items.Add(Voce("Remove from playlist", () =>
            {
                var ids = selezione.Voci.Select(v => v.Id).ToList();
                selezione.Svuota();
                togli(ids);
            }));
        }
    }
}
