using PlayerWeb;

namespace PlayerWeb.Tests;

/// <summary>Come si montano gli script del Mac in WebView2: file identici, contorno nuovo.</summary>
public class ScriptTests
{
    [Fact]
    public void ITreFileEntranoComeSono()
    {
        var bundle = WebScripts.DocumentStart(blockAds: true, WebSoundPath.Graph, silent: false);
        foreach (var name in new[] { "guard", "sound", "deck" })
        {
            var file = WebScripts.Resource(name);
            Assert.False(string.IsNullOrWhiteSpace(file));
            Assert.Contains(file, bundle);
        }
        // l'ordine del Mac: guard, pubblicità, configurazione, suono, piastra
        var guard = bundle.IndexOf(WebScripts.Resource("guard"), StringComparison.Ordinal);
        var ads = bundle.IndexOf(WebAds.Page(), StringComparison.Ordinal);
        var config = bundle.IndexOf("window.__deckConfig = {", StringComparison.Ordinal);
        var sound = bundle.IndexOf(WebScripts.Resource("sound"), StringComparison.Ordinal);
        var deck = bundle.IndexOf(WebScripts.Resource("deck"), StringComparison.Ordinal);
        Assert.True(guard < ads && ads < config && config < sound && sound < deck);
    }

    [Fact]
    public void SuWindowsIlSuonoPassaDalGrafo()
    {
        var graph = WebScripts.DocumentStart(blockAds: false, WebSoundPath.Graph, silent: true);
        Assert.Contains("window.__deckConfig = { sound: 'graph', quiet: 1E-05 };", graph);
        Assert.DoesNotContain("adPlacements", graph);
        Assert.Contains("window.__deckConfig = { sound: 'volume', quiet: 1 };", WebScripts.DocumentStart(false, WebSoundPath.ElementVolume, false));
        Assert.Equal(WebSoundPath.Graph, new WebDeckSettingsProbe().SoundPath);
    }

    [Fact]
    public void IlPonteVaAChromeWebviewSoloPerLaPiastra()
    {
        var bundle = WebScripts.DocumentStart(blockAds: true, WebSoundPath.Graph, silent: false);
        // solo la cornice principale, in https, e solo sul sito o sulla pagina del consenso
        Assert.StartsWith("(function () {\n  if (window.top !== window || location.protocol !== 'https:') return;\n" +
                          "  if (location.hostname !== \"music.youtube.com\" && !/^consent\\.(youtube|google)\\.[a-z]{2,3}(\\.[a-z]{2})?$/.test(location.hostname)) return;",
                          bundle.ReplaceLineEndings("\n"));
        // il ponte: deck.js vede un window con webkit.messageHandlers.deck, che manda a chrome.webview
        Assert.Contains("window.chrome && window.chrome.webview", bundle);
        Assert.Contains("})(deckWindow);", bundle);
        // e nessuno scrive window.webkit fra le cose della pagina
        Assert.DoesNotContain("window.webkit =", bundle);
        // le scritture di volume e muto dei nostri script arrivano all'elemento nonostante guard.js
        Assert.Contains("if (own > 0) native.set.call(this, value)", bundle);
        Assert.Contains("window.__sound[key] = ours(f)", bundle);
    }

    [Fact]
    public void LeChiamateDiventanoFunzioniConIParametri()
    {
        var call = WebScripts.Call("return a + b;", [new("a", 1), new("b", "x\"y")]);
        Assert.Equal("(function (a, b) {\nreturn a + b;\n})(1, \"x\\\"y\");", call);
        var withReply = WebScripts.CallWithReply("return await f(q);", 7, [new("q", true), new("n", 0.5)]);
        Assert.Contains("m.type = '__reply'; m.call = 7;", withReply);
        Assert.Contains("(async function (q, n) {", withReply);
        Assert.Contains("})(true, 0.5);", withReply);
        Assert.Equal("(function () {\nreturn 1;\n})();", WebScripts.Call("return 1;"));
    }

    [Fact]
    public void UnoScriptPerUnSitoSolo()
    {
        var script = WebScripts.ForHost("open.spotify.com", "window.x = 1;");
        Assert.Contains("location.hostname !== \"open.spotify.com\"", script);
        Assert.Contains("window.top !== window", script);
        Assert.Contains("window.x = 1;", script);
    }

    [Fact]
    public void INumeriSonoComeInJavaScript()
    {
        Assert.Equal("0.25", WebScripts.Number(0.25));
        Assert.Equal("-3", WebScripts.Number(-3));
        Assert.Equal("0", WebScripts.Number(double.NaN));
        Assert.Equal("0", WebScripts.Number(double.PositiveInfinity));
        Assert.Equal("\"\\u2028\"", WebScripts.Literal("\u2028"));
        Assert.Equal("\"\\u0001\"", WebScripts.Literal("\u0001"));
    }

    // la configurazione di serie della piastra, senza creare niente di Windows
    sealed record WebDeckSettingsProbe
    {
        public WebSoundPath SoundPath { get; } = new WebDeck.Configuration().SoundPath;
    }
    [Fact]
    public void GliScriptEIMessaggiSoloDalSitoEDalConsenso()
    {
        // Prima sound.js, la configurazione e il ponte giravano anche sull'accesso di Google e sulle pagine /sorry, e i
        // messaggi si accettavano da qualunque pagina della vista.
        Assert.True(WebSite.IsDeckPage("https://music.youtube.com/watch?v=dQw4w9WgXcQ"));
        Assert.True(WebSite.IsDeckPage("https://consent.youtube.com/m?continue=x"));
        Assert.True(WebSite.IsDeckPage("https://consent.google.com/ml"));
        Assert.True(WebSite.IsDeckPage("https://consent.google.co.uk/ml"));
        Assert.False(WebSite.IsDeckPage("http://music.youtube.com/"));
        Assert.False(WebSite.IsDeckPage("https://accounts.google.com/ServiceLogin"));
        Assert.False(WebSite.IsDeckPage("https://www.google.com/sorry/index"));
        Assert.False(WebSite.IsDeckPage("https://consent.attacker.example/"));
        Assert.False(WebSite.IsDeckPage("https://music.youtube.com.attacker.example/"));
        Assert.False(WebSite.IsDeckPage("about:blank"));
        Assert.False(WebSite.IsDeckPage(null));
    }

    [Fact]
    public void UnaRispostaValeSoloDallaPaginaACuiSiEChiesto()
    {
        var replies = new WebReplies();
        var (call, reply) = replies.Register("open.spotify.com");
        static System.Text.Json.JsonElement Reply(long call) =>
            System.Text.Json.JsonDocument.Parse($$"""{"type":"__reply","call":{{call}},"value":"segreto"}""").RootElement.Clone();
        // una pagina diversa che indovina il numero: il messaggio si tiene, la risposta non arriva
        Assert.True(replies.Handle(Reply(call), "attacker.example"));
        Assert.True(replies.Handle(Reply(call), null));
        Assert.False(reply.Task.IsCompleted);
        Assert.True(replies.Handle(Reply(call), "open.spotify.com"));
        Assert.Equal("\"segreto\"", reply.Task.Result);
        // una chiamata fatta mentre la pagina non era https non accetta risposte da nessuno
        var (other, orphan) = replies.Register(null);
        Assert.True(replies.Handle(Reply(other), "open.spotify.com"));
        Assert.False(orphan.Task.IsCompleted);
    }
}
