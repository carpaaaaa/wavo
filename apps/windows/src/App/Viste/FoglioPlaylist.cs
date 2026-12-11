// Traduzione di apps/mac/Sources/App/Viste/FoglioPlaylist.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using static App.Design.Pezzi;
using static App.Design.PezziSociali;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>Il foglio per fare una playlist nuova o cambiarne una: copertina, nome, descrizione, chi la vede.</summary>
public sealed class FoglioPlaylist : UserControl
{
    const int Limite = 300;

    readonly AppModel app;
    /// <summary>null per crearne una nuova.</summary>
    readonly string? id;
    readonly Action chiudi;
    Raccolta? originale;
    /// <summary>La playlist nuova già creata da un Save andato male a metà: riprovando si usa questa, non se ne fa un'altra.</summary>
    Raccolta? creata;
    bool branoMesso;
    string nome = "", descrizione = "";
    Visibilita visibilita = Visibilita.Privata;
    bool collaborativa;
    /// <summary>Gli amici fra cui scegliere chi può cambiare i brani, e quelli scelti (per id).</summary>
    IReadOnlyList<Persona> amici = [];
    HashSet<string> scelti = [], sceltiPrima = [];
    /// <summary>La figura che si vede nel riquadro: quella di prima o il file appena scelto.</summary>
    Uri? figura, nuovoFile;
    bool figuraTolta, salvando;
    string? errore;
    TextBox? campoNome;

    string NomePulito => nome.Trim();

    /// <summary>
    /// Per una playlist nuova: i brani da cui è nata (dal selettore «Add to playlist», o dal menu di più brani scelti),
    /// che entrano appena creata.
    /// </summary>
    readonly IReadOnlyList<PlayerModels.Track>? conBrani;

    public FoglioPlaylist(AppModel app, string? id, Action? chiudi = null, IReadOnlyList<PlayerModels.Track>? conBrani = null)
    {
        this.app = app;
        this.id = id;
        this.conBrani = id is null && conBrani is { Count: > 0 } ? conBrani : null;
        this.chiudi = chiudi ?? (() => app.Foglio = null);
        Width = 520;
        this.Fondo("Fondo");
        Disegna();
        Lavori.Avvia(Leggi);
    }

    void Disegna()
    {
        var pila = new StackPanel { Spacing = 18, Margin = new Thickness(24) };
        pila.Children.Add(Testo(id is null ? "New playlist" : "Edit playlist", 21, Peso.Grassetto, stretto: -0.02));

        var campo = new Campo("Name", nome, t => { nome = t; AggiornaSalva(); }, altezza: 38, raggio: 10, anelloFuoco: false);
        campo.Casella.FontWeight = FontWeight.SemiBold;
        campoNome = campo.Casella;
        var conto = Testo($"{descrizione.Length}/{Limite}", 10.5, Peso.Medio, "Inchiostro3").Cifre();
        var desc = new Campo("Description, if you like", descrizione, t =>
        {
            descrizione = t.Length > Limite ? t[..Limite] : t;
            conto.Text = $"{descrizione.Length}/{Limite}";
        }, righe: 3, altezza: 84, raggio: 10, anelloFuoco: false);
        desc.Casella.MaxLength = Limite;
        desc.Height = 84;
        conto.HorizontalAlignment = HorizontalAlignment.Right;
        conto.VerticalAlignment = VerticalAlignment.Bottom;
        conto.Margin = new Thickness(0, 0, 10, 8);
        desc.Children.Add(conto);
        pila.Children.Add(FilaLarga(16, RiquadroFigura(), Pila(10, campo, desc).Allarga()));

        var chi = Pila(8, Testo("Who can see it", 13, Peso.Semi),
            new Segmenti<Visibilita>(Enum.GetValues<Visibilita>().Select(v => (v, v.Nome())).ToList(), visibilita, v => { visibilita = v; Disegna(); }),
            Testo(visibilita.Spiegazione(), 12, Peso.Medio, "Inchiostro2"));
        var collab = new RigaInterruttore("Collaborative", "Friends you choose can add, remove and move songs", collaborativa, v => { collaborativa = v; Disegna(); });
        var tessera = Pila(12, chi, Filo(), collab);
        if (collaborativa) tessera.Children.Add(SceltaAmici());
        pila.Children.Add(new Border { Padding = new Thickness(16), CornerRadius = new CornerRadius(Tema.Raggio), Child = tessera }.Fondo("Piano"));

        var salva = new Pillola("Save", () => Lavori.Avvia(Salva)) { Name = "salva" };
        var fila = FilaLarga(8, errore is null ? new Panel().Allarga() : Testo(errore, 12, Peso.Medio, "Inchiostro2", righe: 2).Allinea(v: VerticalAlignment.Center).Allarga(),
            new Pillola("Cancel", chiudi, quieta: true), salva);
        fila.Margin = new Thickness(0, 2, 0, 0);
        pila.Children.Add(fila);
        Content = pila;
        AggiornaSalva();
    }

    void AggiornaSalva()
    {
        if (Content is not StackPanel pila || pila.Children[^1] is not Grid fila) return;
        var salva = fila.Children.OfType<Pillola>().LastOrDefault();
        if (salva is null) return;
        salva.IsEnabled = NomePulito.Length > 0 && !salvando;
        salva.Opacity = NomePulito.Length == 0 ? 0.45 : 1;
    }

    /// <summary>Chi può cambiare i brani: gli amici, uno per uno.</summary>
    Control SceltaAmici()
    {
        var titolo = Testo(scelti.Count == 0 ? "Who can edit" : scelti.Count == 1 ? "1 friend can edit" : $"{scelti.Count} friends can edit", 12, Peso.Semi, "Inchiostro3");
        Control? tutti = null;
        if (amici.Count > 0)
        {
            var sonoTutti = amici.All(a => scelti.Contains(a.Id));
            tutti = PulsanteParole(sonoTutti ? "Select none" : "Select all", () => { scelti = sonoTutti ? [] : amici.Take(50).Select(a => a.Id).ToHashSet(); Disegna(); });
        }
        var testa = FilaLarga(8, titolo.Allarga(), tutti);
        if (amici.Count == 0) return Pila(8, testa, Testo("Add friends first, then choose them here.", 12.5, Peso.Medio, "Inchiostro2").Margine(0, 6, 0, 6));
        var righe = new StackPanel();
        foreach (var amico in amici) righe.Children.Add(RigaAmico(amico));
        var scorre = new ScrollViewer { Content = righe, MaxHeight = 184, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden };
        return Pila(8, testa, scorre);
    }

    Control RigaAmico(Persona amico)
    {
        var scelto = scelti.Contains(amico.Id);
        var nome = Testo(amico.Nome, 13, Peso.Semi);
        var handle = Testo("@" + amico.Handle, 12, Peso.Medio, "Inchiostro3");
        nome.VerticalAlignment = handle.VerticalAlignment = VerticalAlignment.Center;
        var fila = Fila(10, new CaselloScelta(scelto), new Avatar(app.Rete, amico.Foto, amico.Nome, 28, amico.Colore), nome, handle);
        var riga = new Panel { Height = 40, Background = Brushes.Transparent, Children = { fila } };
        var b = Premi(riga, () =>
        {
            if (scelto) scelti.Remove(amico.Id); else if (scelti.Count < 50) scelti.Add(amico.Id);
            Disegna();
        }, $"{amico.Nome}, @{amico.Handle}");
        b.RenderTransform = null;
        ToolTip.SetTip(b, null);
        return b;
    }

    /// <summary>Il riquadro della copertina: si preme per scegliere un'immagine (anche animata).</summary>
    Control RiquadroFigura()
    {
        var riquadro = new Panel { Width = 132, Height = 132 };
        if (figura is not null) riquadro.Children.Add(new Immagine(app.Rete, figura.IsFile ? figura : figura.Ridotta(500), Tema.RaggioCopertina, Movimenti.Accesi, 400));
        else
        {
            riquadro.Children.Add(new Border { CornerRadius = new CornerRadius(Tema.RaggioCopertina) }.Fondo("Piano"));
            var vuota = Pila(6, new Icona { Nome = "photo", Misura = 15 }.Colore(Icona.ColoreProperty, "Inchiostro2"), Testo("Cover", 12, Peso.Semi, "Inchiostro2"));
            foreach (var c in vuota.Children) c.HorizontalAlignment = HorizontalAlignment.Center;
            vuota.VerticalAlignment = VerticalAlignment.Center;
            riquadro.Children.Add(vuota);
        }
        var b = Premi(riquadro, () => _ = Scegli(), figura is null ? "Choose a cover" : "Change cover");
        ToolTip.SetTip(b, "Choose an image, animated ones too, or drag it here");
        b.VerticalAlignment = VerticalAlignment.Top;
        if (figura is null) return b;
        // a 6 dal bordo di una figura di raggio 12: tondo, sta nell'angolo senza toccarlo
        var togli = Premi(new Border
        {
            Width = 22, Height = 22, CornerRadius = new CornerRadius(11),
            Child = new Icona { Nome = "xmark", Misura = 9, Peso = PesoIcona.Grassetto }.Colore(Icona.ColoreProperty, "Inchiostro"),
        }.Fondo("Fondo"), TogliFigura, "Remove cover");
        togli.HorizontalAlignment = HorizontalAlignment.Right;
        togli.VerticalAlignment = VerticalAlignment.Top;
        togli.Margin = new Thickness(6);
        togli.Opacity = 0;
        togli.Morbido();
        var tutto = new Panel { Width = 132, Height = 132, VerticalAlignment = VerticalAlignment.Top, Children = { b, togli } };
        tutto.PointerEntered += (_, _) => togli.Opacity = 1;
        tutto.PointerExited += (_, _) => togli.Opacity = 0;
        return tutto;
    }

    // MARK: Azioni

    async Task Leggi()
    {
        IReadOnlyList<Persona> letti = [];
        try { letti = await app.Servizi.Sociale.Amici(); } catch { }
        Raccolta? letta = null;
        if (id is not null) try { letta = await app.Servizi.Libreria.Playlist(id); } catch { }
        await Dispatcher.UIThread.InvokeAsync(() =>
        {
            if (letta is null) { amici = letti; Disegna(); if (id is null) campoNome?.Focus(); return; }
            // chi collabora già resta nell'elenco anche se non è più fra gli amici, così lo si può togliere
            amici = letta.Collaboratori.Where(c => letti.All(a => a.Id != c.Id)).Concat(letti).ToList();
            scelti = letta.Collaboratori.Select(c => c.Id).ToHashSet();
            sceltiPrima = scelti.ToHashSet();
            originale = letta;
            nome = letta.Titolo;
            descrizione = letta.Descrizione;
            visibilita = letta.Visibilita;
            collaborativa = letta.Collaborativa;
            figura = letta.Figura;
            Disegna();
        });
    }

    async Task Scegli()
    {
        if (TopLevel.GetTopLevel(this)?.StorageProvider is not { } archivio) return;
        var file = await archivio.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            Title = "Choose an image for the cover", AllowMultiple = false,
            FileTypeFilter = [new FilePickerFileType("Images") { Patterns = ["*.png", "*.jpg", "*.jpeg", "*.gif", "*.webp", "*.bmp"] }],
        });
        if (file.Count == 0) return;
        figura = nuovoFile = app.Rete.FileScelto(file[0].Path);
        figuraTolta = false;
        Disegna();
    }

    void TogliFigura()
    {
        nuovoFile = null;
        figuraTolta = true;
        // senza immagine scelta torna la copertina del primo brano, se c'è
        figura = originale?.Voci.FirstOrDefault()?.Brano.Artwork;
        Disegna();
    }

    async Task Salva()
    {
        if (NomePulito.Length == 0 || salvando) return;
        salvando = true;
        var libreria = app.Servizi.Libreria;
        try
        {
            var raccolta = originale ?? creata ?? (creata = await libreria.Crea(NomePulito));
            raccolta = raccolta with { Titolo = NomePulito, Descrizione = descrizione.Trim(), Visibilita = visibilita, Collaborativa = collaborativa };
            await libreria.Salva(raccolta);
            // chi può cambiare i brani: solo se la scelta è cambiata (una playlist nuova parte senza nessuno)
            if (collaborativa && !scelti.SetEquals(sceltiPrima))
                await libreria.ImpostaCollaboratori(amici.Where(a => scelti.Contains(a.Id)).ToList(), raccolta.Id);
            if (nuovoFile is not null) await libreria.ImpostaCopertina(raccolta.Id, nuovoFile);
            else if (figuraTolta) await libreria.ImpostaCopertina(raccolta.Id, null);
            if (conBrani is not null && !branoMesso)
            {
                await libreria.Aggiungi(conBrani, raccolta.Id);
                branoMesso = true;
            }
            await app.Scaffale.Cambiata();
            await Dispatcher.UIThread.InvokeAsync(() =>
            {
                chiudi();
                // una playlist nuova si apre subito: è lì che si riempie
                if (id is null) app.Vai(Pagina.Playlist(raccolta.Id));
            });
        }
        catch (Exception e)
        {
            errore = e is Avviso a ? a.Testo : "Couldn't save. Try again";
            await Dispatcher.UIThread.InvokeAsync(Disegna);
        }
        finally { salvando = false; }
    }
}
