// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Support/PlistXML.swift.
using System.Globalization;
using System.Text;
using System.Xml;

namespace PlayerImport;

/// <summary>
/// Un lettore minimo di property list in XML. Su Windows non c'è il lettore di sistema del Mac: questo basta per le
/// librerie esportate da Apple Music o iTunes, anche quando hanno caratteri fuori posto. Le property list binarie
/// (<c>bplist</c>) non si leggono.
/// </summary>
internal static class PlistXmlReader
{
    /// <summary>
    /// Un contenitore in costruzione. È una classe perché una libreria ha decine di migliaia di voci e copiarle a ogni
    /// aggiunta costerebbe troppo.
    /// </summary>
    sealed class Node(bool isList)
    {
        public readonly Dictionary<string, object?> Dictionary = new(StringComparer.Ordinal);
        public readonly List<object?> List = [];
        public string? Key;
        public bool IsList { get; } = isList;
        public object Value => IsList ? List : Dictionary;
    }

    /// <summary>L'albero della property list (dizionari, liste, testi, numeri, date), o <c>null</c> se il file non si legge.</summary>
    public static object? Parse(byte[] data)
    {
        var settings = new XmlReaderSettings
        {
            DtdProcessing = DtdProcessing.Ignore,
            XmlResolver = null,
            CheckCharacters = false,
            IgnoreComments = true,
            IgnoreProcessingInstructions = true,
        };
        var stack = new List<Node>();
        var text = new StringBuilder();
        object? root = null;

        void Add(object? value)
        {
            if (stack.Count == 0) { root = value; return; }
            var node = stack[^1];
            if (node.IsList)
            {
                node.List.Add(value);
            }
            else if (node.Key is { } key)
            {
                node.Dictionary[key] = value;
                node.Key = null;
            }
        }

        void End(string name)
        {
            var content = text.ToString();
            switch (name)
            {
                case "key": if (stack.Count > 0) stack[^1].Key = content; break;
                case "string": Add(content); break;
                case "integer": Add(Numbers.ParseLong(content.Trimmed()) ?? 0L); break;
                case "real":
                    Add(Numbers.ParseDouble(content.Trimmed()) ?? 0.0);
                    break;
                case "true": Add(true); break;
                case "false": Add(false); break;
                case "date": Add(ImportDates.Parse(content) is { } date ? date : content); break;
                case "data":
                    try { Add(Convert.FromBase64String(new string(content.Where(c => !char.IsWhiteSpace(c)).ToArray()))); }
                    catch (FormatException) { Add(System.Array.Empty<byte>()); }
                    break;
                case "dict" or "array":
                    if (stack.Count > 0)
                    {
                        var done = stack[^1];
                        stack.RemoveAt(stack.Count - 1);
                        Add(done.Value);
                    }
                    break;
            }
            text.Clear();
        }

        try
        {
            using var stream = new MemoryStream(data);
            using var reader = XmlReader.Create(stream, settings);
            while (reader.Read())
            {
                switch (reader.NodeType)
                {
                    case XmlNodeType.Element:
                        var name = reader.LocalName;
                        var empty = reader.IsEmptyElement;
                        text.Clear();
                        if (name == "dict") stack.Add(new Node(isList: false));
                        else if (name == "array") stack.Add(new Node(isList: true));
                        // «<true/>» non ha un elemento di chiusura
                        if (empty) End(name);
                        break;
                    case XmlNodeType.Text or XmlNodeType.CDATA or XmlNodeType.Whitespace or XmlNodeType.SignificantWhitespace:
                        text.Append(reader.Value);
                        break;
                    case XmlNodeType.EndElement:
                        End(reader.LocalName);
                        break;
                }
            }
        }
        catch (XmlException)
        {
            return null;
        }
        return root;
    }
}
