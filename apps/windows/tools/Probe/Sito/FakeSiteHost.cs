using System.Runtime.Versioning;
using Microsoft.Web.WebView2.Core;

namespace Probe.Sito;

/// <summary>Serve il sito finto a una vista WebView2, dal codice: ogni richiesta passa di qui e nessuna esce.</summary>
[SupportedOSPlatform("windows")]
public static class FakeSiteHost
{
    /// <summary>
    /// Da chiamare prima della prima navigazione (lo fa <c>WebEnvironmentOptions.ConfigureView</c>). Le richieste a
    /// <see cref="FakeSite.Origin"/> hanno la risposta finta; tutte le altre un rifiuto.
    /// </summary>
    public static void Install(CoreWebView2 view, CoreWebView2Environment environment, FakeSite site, Action<string>? log = null)
    {
        view.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All);
        view.WebResourceRequested += (_, e) =>
        {
            var uri = e.Request.Uri;
            if (!Uri.TryCreate(uri, UriKind.Absolute, out var url) || url.Scheme is not ("http" or "https")) return;
            if (url.Host == "music.youtube.com" && site.File(url.AbsolutePath) is { } file)
            {
                e.Response = environment.CreateWebResourceResponse(new MemoryStream(file.Body), 200, "OK",
                    $"Content-Type: {file.Type}\r\nCache-Control: no-store\r\nAccess-Control-Allow-Origin: {FakeSite.Origin}");
                return;
            }
            log?.Invoke("refused " + uri);
            e.Response = environment.CreateWebResourceResponse(null, url.Host == "music.youtube.com" ? 404 : 403, "Not here", "");
        };
    }
}
