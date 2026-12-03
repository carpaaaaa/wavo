// Il profilo e i badge come li mostra l'app: la parte di dati di apps/mac/Sources/App/Viste/VistaProfilo.swift.
// Le pagine sociali (profilo, badge, amici, classifica) arrivano in un'altra parte del lavoro: qui servono ai servizi.
using PlayerModels;

namespace App.Stato;

/// <summary>Un riconoscimento sul profilo. Il nome e la spiegazione stanno qui, il server manda solo l'identificativo.</summary>
public sealed record Badge(string Id, string? Stagione = null, int? Posto = null, int? Livello = null, DateTimeOffset? Ottenuto = null)
{
    public string Chiave => Id + (Stagione ?? "");

    public (string Nome, string Spiegazione) Aspetto => Id switch
    {
        "founder" => ("Founder", "Started the app"),
        "founder_friend" => ("Founder's friend", "Here from day one"),
        "supporter" => ("Supporter", "Bought the project a coffee"),
        "member" => ("Member" + (Livello is int l ? $", tier {l}" : ""), "Supports the project every month"),
        "contributor" => ("Contributor", "Helped build the app"),
        "early_supporter" => ("First hundred", "One of the first 100 to join"),
        "season_champion" => ("Top listener", "First on the leaderboard"),
        "season_podium" => ("On the podium", "In the top three"),
        "season_top10" => ("Top ten", "At the top of the month's leaderboard"),
        "minutes_1k" => ("1,000 minutes", "Of listening"),
        "minutes_10k" => ("10,000 minutes", "Of listening"),
        "minutes_100k" => ("100,000 minutes", "Of listening"),
        "streak_7" => ("7 days in a row", "Listened every day for a week"),
        "streak_30" => ("30 days in a row", "Listened every day for a month"),
        "streak_100" => ("100 days in a row", "Listened every day for 100 days"),
        "curator" => ("Curator", "10 people follow one of their playlists"),
        "curator_100" => ("Tastemaker", "100 people follow one of their playlists"),
        "curator_1k" => ("Trendsetter", "1,000 people follow one of their playlists"),
        "host" => ("Host", "Started 10 jams"),
        "mover" => ("Moved in", "Brought their library here"),
        _ => (Id, ""),
    };

    /// <summary>La seconda riga del cartellino: per quelli di stagione il mese e il posto, per gli altri cosa vuol dire.</summary>
    public string? Dettaglio
    {
        get
        {
            if (Stagione is { } s) return Posto is int p ? $"{Mese(s)}, {Ordinale(p)} place" : Mese(s);
            return Aspetto.Spiegazione.Length == 0 ? null : Aspetto.Spiegazione;
        }
    }

    public static string Mese(string stagione)
    {
        var parti = stagione.Split('-');
        if (parti.Length != 2 || !int.TryParse(parti[0], out var anno) || !int.TryParse(parti[1], out var mese) || mese is < 1 or > 12) return stagione;
        string[] nomi = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
        return $"{nomi[mese - 1]} {anno}";
    }

    /// <summary>1st, 2nd, 3rd, 4th, 11th, 21st…</summary>
    public static string Ordinale(int n)
    {
        var fine = (n % 100) is 11 or 12 or 13 ? "th" : (n % 10) switch { 1 => "st", 2 => "nd", 3 => "rd", _ => "th" };
        return $"{n}{fine}";
    }
}

/// <summary>Il profilo di una persona come lo mostra l'app.</summary>
public sealed record Profilo
{
    public required string Nome { get; init; }
    public required string Handle { get; init; }
    public string Bio { get; init; } = "";
    public Uri? Foto { get; init; }
    public Uri? Banner { get; init; }
    /// <summary>Le due tinte della scheda e il verso della sfumatura in gradi.</summary>
    public IReadOnlyList<uint> Sfumatura { get; init; } = [];
    public double Verso { get; init; } = 135;
    public IReadOnlyList<Badge> Badge { get; init; } = [];
    public IReadOnlyList<Album> Vetrina { get; init; } = [];
    public int Amici { get; init; }
    public int OreStagione { get; init; }
    public int? PostoStagione { get; init; }
    public int GiorniDiFila { get; init; }
    public bool GiorniNoti { get; init; } = true;

    public sealed record Progressi(int Minuti, int Serie, int? Follower, int? Stanze);
    public Progressi? Avanzamento { get; init; }

    public enum EffettoNome { Nessuno, Tinta, Sfumato, Onda, Luccichio, Macchina, Rilievo }
    public enum CarattereNome { Jakarta, Grotesk, Serif, Wide }
    public sealed record Anello(uint Colore, bool Doppio = false);
    public sealed record Legame(string Tipo, Uri Url, string? Etichetta = null);
    public sealed record Lista(string Id, string Nome, Uri? Copertina);

    public Uri? Sfondo { get; init; }
    public double SchedaOpacita { get; init; } = 1;
    public double SchedaSfocatura { get; init; }
    public EffettoNome Effetto { get; init; } = EffettoNome.Nessuno;
    public CarattereNome Carattere { get; init; } = CarattereNome.Jakarta;
    public Anello? AnelloFoto { get; init; }
    /// <summary>Chi ha i bonus dei membri (un abbonamento attivo o founder): solo loro hanno il banner dietro la voce in classifica.</summary>
    public bool Membro { get; init; }
    /// <summary>Il bordo della scheda dei membri: <c>gold</c>, <c>shadow</c> o <c>neon</c>. Lo disegna la classifica sul podio.</summary>
    public string? Bordo { get; init; }
    /// <summary>Le canzoni del profilo, fino a 3, in ordine.</summary>
    public IReadOnlyList<Track> Inni { get; init; } = [];
    public string Luogo { get; init; } = "";
    public string Pronomi { get; init; } = "";
    public IReadOnlyList<Legame> Legami { get; init; } = [];
    public int? Visite { get; init; }
    public string? Discord { get; init; }
    public string Id { get; init; } = "";
    /// <summary>Il colore che rappresenta la persona negli elenchi: è la prima tinta della scheda.</summary>
    public uint? Accento { get; init; }
    public IReadOnlyList<Badge> BadgeOttenuti { get; init; } = [];
    public StatoAmicizia Amicizia { get; init; } = StatoAmicizia.Io;
    public Track? Ascolta { get; init; }
    public bool Suona { get; init; }
    /// <summary>Vero se adesso posso seguire la sua sessione («Listen along»): lo dice il server, secondo la sua scelta.</summary>
    public bool PuoiAscoltare { get; init; }
    /// <summary>Nota veloce, cosa ascolta adesso (con la posizione) e la stanza che ospita (Stato/ProfiloVivo.cs).</summary>
    public Vivo Vivo { get; init; } = new();
    public IReadOnlyList<Lista> Playlist { get; init; } = [];
    public IReadOnlyList<Persona> InComune { get; init; } = [];
}
