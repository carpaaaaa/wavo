// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Lyrics/TTML.swift.
using System.Text;
using System.Xml;

namespace PlayerCore;

/// <summary>
/// I testi in TTML: il formato che porta i tempi di ogni sillaba, chi canta (nei duetti) e i cori.
///
/// Com'è fatto: ogni <c>&lt;p begin end&gt;</c> è una riga; dentro, ogni <c>&lt;span begin end&gt;</c> è una parola o
/// una sillaba. Le sillabe di una stessa parola sono <c>&lt;span&gt;</c> attaccati, senza spazio in mezzo: qui tornano
/// una parola sola, che parte dalla prima sillaba e finisce con l'ultima, e i tempi delle sillabe restano in
/// <see cref="TimedWord.Syllables"/>. <c>ttm:agent</c> sulla riga dice chi canta; uno
/// <c>&lt;span ttm:role="x-bg"&gt;</c> raccoglie i cori; ogni <c>&lt;div&gt;</c> è una strofa. Un file con le sole righe
/// (senza <c>&lt;span&gt;</c> a tempo) si legge lo stesso: le parole si stimano, come per un LRC.
/// </summary>
public static class Ttml
{
    /// <summary>
    /// Un file letto: il testo, e quanto dura il brano secondo il file (<c>&lt;body dur&gt;</c>), se lo dice. La durata
    /// serve a capire se il testo è di un'altra edizione del brano (<see cref="DurationOffset"/>).
    /// </summary>
    public sealed record Document(Lyrics Lyrics, double? Duration);

    /// <summary>Il testo letto, o <c>null</c> se non è TTML valido o non ha righe a tempo.</summary>
    public static Lyrics? Parse(string text, double? trackDuration = null) => ReadDocument(text, trackDuration)?.Lyrics;

    public static Document? ReadDocument(string text, double? trackDuration = null)
    {
        var reader = new Reader();
        try
        {
            // come XMLParser con i nomi senza spazi dei nomi: il prefisso lo sceglie chi scrive il file, e uno non
            // dichiarato non deve far fallire la lettura
            using var xml = new XmlTextReader(new StringReader(text))
            {
                Namespaces = false,
                DtdProcessing = DtdProcessing.Ignore,
                XmlResolver = null,
                WhitespaceHandling = WhitespaceHandling.All,
            };
            while (xml.Read())
            {
                switch (xml.NodeType)
                {
                    case XmlNodeType.Element:
                        var name = xml.Name;
                        var empty = xml.IsEmptyElement;
                        var attributes = new Dictionary<string, string>();
                        if (xml.MoveToFirstAttribute())
                        {
                            do attributes[Reader.Local(xml.Name)] = xml.Value; while (xml.MoveToNextAttribute());
                            xml.MoveToElement();
                        }
                        reader.Start(name, attributes);
                        if (empty) reader.End(name);
                        break;
                    case XmlNodeType.EndElement:
                        reader.End(xml.Name);
                        break;
                    case XmlNodeType.Text:
                    case XmlNodeType.Whitespace:
                    case XmlNodeType.SignificantWhitespace:
                        // i blocchi CDATA no: XMLParser li dà a parte, e nel Swift nessuno li ascolta
                        reader.Characters(xml.Value);
                        break;
                }
            }
        }
        catch (XmlException)
        {
            // un file troncato darebbe un testo che finisce a metà canzone: meglio niente, e si chiede a un'altra fonte
            return null;
        }
        if (reader.Lyrics(trackDuration) is not { } lyrics) return null;
        return new Document(lyrics, reader.BodyDuration);
    }

    /// <summary>I tempi come li scrive TTML: <c>mm:ss.fff</c>, <c>hh:mm:ss.fff</c>, <c>ss.fff</c>, <c>12.3s</c>, e anche <c>500ms</c>, <c>2m</c>, <c>1h</c>.</summary>
    internal static double? Seconds(string raw)
    {
        var s = Text.TrimAll(raw);
        if (s.Length == 0) return null;
        if (s.Contains(':'))
        {
            var parts = s.Split(':');
            if (parts.Length is not (2 or 3)) return null;
            var total = 0.0;
            foreach (var part in parts)
            {
                if (Number(part) is not double value) return null;
                total = total * 60 + value;
            }
            return total;
        }
        foreach (var (suffix, scale) in new[] { ("ms", 0.001), ("h", 3600.0), ("m", 60.0), ("s", 1.0) })
            if (s.EndsWith(suffix, StringComparison.Ordinal)) return Number(s[..^suffix.Length]) is double v ? v * scale : null;
        return Number(s);
    }

    static double? Number(string s)
    {
        if (s.Length == 0 || !s.All(c => char.IsAsciiDigit(c) || c == '.')) return null;
        return Text.Double(s);
    }

    // Lettura

    /// <summary>Un pezzo di riga, nell'ordine in cui compare.</summary>
    abstract record Token
    {
        /// <summary>Un pezzo col suo tempo: una parola, una sillaba, o più parole insieme.</summary>
        public sealed record Timed(string Text, double Begin, double? End) : Token;
        /// <summary>Testo senza tempo suo.</summary>
        public sealed record Untimed(string Text) : Token;
        /// <summary>Uno spazio: qui finisce una parola.</summary>
        public sealed record Space : Token;
    }

    sealed class Paragraph
    {
        public double? Begin;
        public double? End;
        public string? Agent;
        public int Div;
        public List<Token> Main = [];
        public List<Token> Background = [];
    }

    sealed class Span
    {
        public double? Begin;
        public double? End;
        public bool Background;
        public StringBuilder Buffer = new();
        public bool HasChildren;
    }

    sealed class Reader
    {
        readonly List<(string Id, string Type)> agents = [];
        readonly List<Paragraph> paragraphs = [];
        public double? BodyDuration { get; private set; }
        bool inBody;
        int div;
        Paragraph? open;
        readonly StringBuilder loose = new();
        readonly List<Span> spans = [];
        /// <summary>Dentro una traduzione o una traslitterazione: non è testo cantato, si salta tutto.</summary>
        int skipping;

        /// <summary>Il nome senza il prefisso (<c>ttm:agent</c> → <c>agent</c>): il prefisso lo sceglie chi scrive il file.</summary>
        internal static string Local(string name)
        {
            var parts = name.Split(':', StringSplitOptions.RemoveEmptyEntries);
            return parts.Length > 0 ? parts[^1] : name;
        }

        static double? Time(Dictionary<string, string> attributes, string key) =>
            attributes.TryGetValue(key, out var v) ? Seconds(v) : null;

        public void Start(string elementName, Dictionary<string, string> attributes)
        {
            if (skipping > 0) { skipping++; return; }
            switch (Local(elementName))
            {
                case "agent":
                    if (!inBody && attributes.TryGetValue("id", out var id))
                        agents.Add((id, attributes.TryGetValue("type", out var type) ? type : "person"));
                    break;
                case "body":
                    inBody = true;
                    BodyDuration = Time(attributes, "dur");
                    break;
                case "div":
                    if (inBody) div++;
                    break;
                case "p":
                    if (!inBody) return;
                    open = new Paragraph
                    {
                        Begin = Time(attributes, "begin"), End = Time(attributes, "end"),
                        Agent = attributes.TryGetValue("agent", out var agent) ? agent : null, Div = div,
                    };
                    loose.Clear();
                    spans.Clear();
                    break;
                case "span":
                    if (open is null) return;
                    FlushPending();
                    var role = attributes.TryGetValue("role", out var r) ? r : "";
                    if (role is "x-translation" or "x-roman") { skipping = 1; return; }
                    var inherited = spans.Count > 0 && spans[^1].Background;
                    if (spans.Count > 0) spans[^1].HasChildren = true;
                    spans.Add(new Span { Begin = Time(attributes, "begin"), End = Time(attributes, "end"), Background = inherited || role == "x-bg" });
                    break;
                case "br":
                    if (open is null) return;
                    FlushPending();
                    Append(new Token.Space(), spans.Count > 0 && spans[^1].Background);
                    break;
            }
        }

        public void End(string elementName)
        {
            if (skipping > 0) { skipping--; return; }
            switch (Local(elementName))
            {
                case "span":
                    if (open is null || spans.Count == 0) return;
                    var span = spans[^1];
                    spans.RemoveAt(spans.Count - 1);
                    var buffer = span.Buffer.ToString();
                    if (span.HasChildren || span.Begin is null)
                    {
                        Between(buffer, span.Background);
                    }
                    else if (span.Begin is double begin)
                    {
                        if (Text.TrimAll(buffer).Length == 0)
                        {
                            if (buffer.Length > 0) Append(new Token.Space(), span.Background);
                        }
                        else Append(new Token.Timed(buffer, begin, span.End), span.Background);
                    }
                    break;
                case "p":
                    if (open is null) return;
                    Between(loose.ToString(), false);
                    loose.Clear();
                    paragraphs.Add(open);
                    open = null;
                    spans.Clear();
                    break;
                case "body":
                    inBody = false;
                    break;
            }
        }

        public void Characters(string text)
        {
            if (skipping != 0 || open is null) return;
            if (spans.Count == 0) loose.Append(text); else spans[^1].Buffer.Append(text);
        }

        /// <summary>Il testo raccolto finora fuori dai pezzi a tempo, quando ne comincia uno nuovo.</summary>
        void FlushPending()
        {
            if (spans.Count == 0)
            {
                Between(loose.ToString(), false);
                loose.Clear();
            }
            else
            {
                var last = spans[^1];
                Between(last.Buffer.ToString(), last.Background);
                last.Buffer.Clear();
            }
        }

        /// <summary>Testo che sta fra un pezzo e l'altro: di solito è solo lo spazio che separa due parole.</summary>
        void Between(string text, bool background)
        {
            if (text.Length == 0) return;
            var trimmed = Text.TrimAll(text);
            if (trimmed.Length == 0) { Append(new Token.Space(), background); return; }
            if (char.IsWhiteSpace(text[0])) Append(new Token.Space(), background);
            Append(new Token.Untimed(trimmed), background);
            if (char.IsWhiteSpace(text[^1])) Append(new Token.Space(), background);
        }

        void Append(Token token, bool background)
        {
            if (open is null) return;
            if (background) open.Background.Add(token); else open.Main.Add(token);
        }

        // Dalle righe lette al testo

        sealed record Draft(double Begin, double? End, List<TimedWord> Words, List<string> Texts, BackgroundVocals? Background, string? Agent, int Div);

        public Lyrics? Lyrics(double? trackDuration)
        {
            var drafts = new List<Draft>();
            foreach (var p in paragraphs)
            {
                var main = Words(p.Main, p.Begin, p.End);
                if (main.Words.Count == 0 && main.Texts.Count == 0) continue;
                double? begin = p.Begin ?? (main.Words.Count > 0 ? main.Words[0].Start : null);
                if (begin is not double b) continue;
                var back = Words(p.Background, p.Begin, p.End);
                BackgroundVocals? background = back.Words.Count > 0 ? new BackgroundVocals(back.Words[0].Start, back.Words[^1].End, back.Words) : null;
                drafts.Add(new Draft(b, p.End, main.Words, main.Texts, background, p.Agent, p.Div));
            }
            if (drafts.Count == 0) return null;
            drafts = drafts.OrderBy(d => d.Begin).ToList();
            var total = trackDuration ?? BodyDuration;

            double NextBegin(int i)
            {
                if (i + 1 < drafts.Count) return drafts[i + 1].Begin;
                return total is double t ? Math.Max(t, drafts[i].Begin + 1) : (drafts[i].End ?? drafts[i].Begin + 5);
            }
            // il tempo che ha una riga senza parole a tempo: fino alla sua fine detta, e mai oltre la riga dopo
            double Available(int i)
            {
                var next = NextBegin(i);
                var end = drafts[i].End is double e ? Math.Min(e, next) : next;
                return Math.Max(0.3, (end > drafts[i].Begin ? end : next) - drafts[i].Begin);
            }

            // il passo delle righe senza parole a tempo, come per un LRC
            var room = new Dictionary<int, int>();
            var measures = new List<(double Available, double Weight)>();
            for (var i = 0; i < drafts.Count; i++)
            {
                if (drafts[i].Words.Count > 0) continue;
                room[i] = measures.Count;
                measures.Add((Available(i), drafts[i].Texts.Sum(WordTiming.Weight)));
            }

            var voices = VoiceMap(drafts.Where(d => d.Agent is not null).Select(d => d.Agent!).ToList());
            var lines = new List<TimedLine>();
            bool real = false, estimated = false;
            var stanzaStarts = new List<int>();
            int? lastDiv = null;
            for (var i = 0; i < drafts.Count; i++)
            {
                var draft = drafts[i];
                TimedLine line;
                if (draft.Words.Count > 0)
                {
                    real = true;
                    line = new TimedLine(Math.Min(draft.Begin, draft.Words[0].Start), draft.Words[^1].End, draft.Words);
                }
                else
                {
                    estimated = true;
                    var pace = room.TryGetValue(i, out var r) ? WordTiming.Pace(r, measures) : null;
                    var words = WordTiming.Estimate(draft.Texts, draft.Begin, Available(i), pace);
                    if (words.Count == 0) continue;
                    line = new TimedLine(draft.Begin, words[^1].End, words);
                    // la fine detta della frase, se prima della riga dopo resta silenzio
                    if (draft.End is double end && end > draft.Begin && NextBegin(i) - end > 0.3) line = line with { Closed = end };
                }
                line = line with
                {
                    Voice = draft.Agent is not null && voices.TryGetValue(draft.Agent, out var voice) ? voice : null,
                    Background = draft.Background,
                };
                if (draft.Div != lastDiv) { stanzaStarts.Add(lines.Count); lastDiv = draft.Div; }
                lines.Add(line);
            }
            if (lines.Count == 0) return null;
            return new Lyrics(lines, real && !estimated) { StanzaStarts = stanzaStarts.Count > 1 ? stanzaStarts : [] };
        }

        /// <summary>
        /// Dalle sigle del file alle due parti sullo schermo: i gruppi sono <c>group</c>; le persone, nell'ordine in cui
        /// il file le presenta (o in cui cantano, se non le presenta), si alternano fra <c>v1</c> e <c>v2</c>.
        /// </summary>
        Dictionary<string, LyricVoice> VoiceMap(List<string> used)
        {
            var map = new Dictionary<string, LyricVoice>();
            var people = 0;
            var seen = new HashSet<string>();
            foreach (var id in agents.Select(a => a.Id).Concat(used))
            {
                if (!seen.Add(id)) continue;
                var type = agents.FirstOrDefault(a => a.Id == id).Type ?? "person";
                if (type == "group") { map[id] = LyricVoice.Group; continue; }
                map[id] = people % 2 == 0 ? LyricVoice.V1 : LyricVoice.V2;
                people++;
            }
            return map;
        }
    }

    sealed class Piece
    {
        public string Text = "";
        public double? Start;
        public double? End;
        public List<(string Text, double Start, double? End)> Syllables = [];
    }

    /// <summary>Le parole di una riga dai suoi pezzi. <c>Texts</c> sono le parole senza tempo, quando la riga non ne ha nessuno.</summary>
    static (List<TimedWord> Words, List<string> Texts) Words(List<Token> tokens, double? lineBegin, double? lineEnd)
    {
        var pieces = new List<Piece>();
        Piece? current = null;
        void Close()
        {
            if (current is { } piece && piece.Text.Length > 0) pieces.Add(piece);
            current = null;
        }
        foreach (var token in tokens)
        {
            switch (token)
            {
                case Token.Space:
                    Close();
                    break;
                case Token.Untimed u:
                    Close();
                    foreach (var word in PlayerCore.Text.WhitespaceWords(u.Text)) pieces.Add(new Piece { Text = word });
                    break;
                case Token.Timed t:
                    var raw = t.Text;
                    var trimmed = PlayerCore.Text.TrimAll(raw);
                    if (trimmed.Length == 0) { Close(); continue; }
                    if (char.IsWhiteSpace(raw[0])) Close();
                    var parts = PlayerCore.Text.WhitespaceWords(trimmed);
                    if (parts.Count > 1)
                    {
                        // più parole in un pezzo solo: si dividono il suo tempo secondo il peso
                        Close();
                        var duration = Math.Max(0.08, (t.End ?? t.Begin + 0.3 * parts.Count) - t.Begin);
                        foreach (var word in WordTiming.Spread(parts, t.Begin, duration, hold: false))
                            pieces.Add(new Piece { Text = word.Text, Start = word.Start, End = word.End });
                    }
                    else if (current is { Start: not null } piece)
                    {
                        // attaccato al pezzo prima, senza spazio: è un'altra sillaba della stessa parola
                        piece.Text += trimmed;
                        piece.End = t.End;
                        piece.Syllables.Add((trimmed, t.Begin, t.End));
                    }
                    else
                    {
                        Close();
                        current = new Piece { Text = trimmed, Start = t.Begin, End = t.End, Syllables = [(trimmed, t.Begin, t.End)] };
                    }
                    if (char.IsWhiteSpace(raw[^1])) Close();
                    break;
            }
        }
        Close();

        if (!pieces.Any(p => p.Start is not null)) return ([], pieces.Select(p => p.Text).ToList());

        // i pezzi a tempo senza fine detta finiscono dove comincia il prossimo
        for (var i = 0; i < pieces.Count; i++)
        {
            if (pieces[i].Start is null || pieces[i].End is not null) continue;
            var next = pieces.Skip(i + 1).FirstOrDefault(p => p.Start is not null)?.Start;
            pieces[i].End = next ?? lineEnd ?? (pieces[i].Start ?? 0) + 0.4;
        }
        // il testo senza tempo in mezzo a una riga a tempo prende il posto che resta fra i vicini
        var k = 0;
        while (k < pieces.Count)
        {
            if (pieces[k].Start is not null) { k++; continue; }
            var j = k;
            while (j < pieces.Count && pieces[j].Start is null) j++;
            double? from = k > 0 ? pieces[k - 1].End : (lineBegin ?? (j < pieces.Count ? pieces[j].Start : null));
            double? to = j < pieces.Count ? pieces[j].Start : (lineEnd ?? from);
            if (from is double f && to is double tt)
            {
                var texts = pieces.Skip(k).Take(j - k).Select(p => p.Text).ToList();
                var spread = WordTiming.Spread(texts, f, Math.Max(0.02 * (j - k), tt - f), hold: false);
                for (var w = 0; w < spread.Count; w++) { pieces[k + w].Start = spread[w].Start; pieces[k + w].End = spread[w].End; }
            }
            k = j;
        }

        var words = new List<TimedWord>();
        foreach (var piece in pieces)
        {
            if (piece.Start is not double start) continue;
            var end = Math.Max(start + 0.01, piece.End ?? start + 0.4);
            var syllables = new List<TimedSyllable>();
            if (piece.Syllables.Count > 1)
            {
                for (var s = 0; s < piece.Syllables.Count; s++)
                {
                    var syllable = piece.Syllables[s];
                    var stop = syllable.End ?? (s + 1 < piece.Syllables.Count ? piece.Syllables[s + 1].Start : end);
                    syllables.Add(new TimedSyllable(syllable.Text, syllable.Start, Math.Max(0.01, stop - syllable.Start)));
                }
            }
            words.Add(new TimedWord(piece.Text, start, end - start, syllables));
        }
        return (words, []);
    }
}
