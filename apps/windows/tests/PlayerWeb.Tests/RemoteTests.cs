// Traduzione di Packages/PlayerWeb/Tests/PlayerWebTests/RemoteTests.swift: la stessa tabella, che deve restare uguale.
using PlayerWeb;

namespace PlayerWeb.Tests;

public class RemoteTests
{
    static readonly WebDeckState[] ConBrano = [WebDeckState.Playing, WebDeckState.Paused, WebDeckState.Buffering, WebDeckState.AdPlaying];

    /// <summary>Il caso del registro di carpa: a ogni cambio brano la piastra appena spenta riceve due «pausa».</summary>
    [Fact]
    public void LaPausaDaUnaPiastraSpentaNonFermaLaMusica()
    {
        foreach (var active in new[] { false, true })
        {
            Assert.False(WebEngine.AcceptsRemote("pause", active, WebDeckState.Idle));
            Assert.False(WebEngine.AcceptsRemote("play", active, WebDeckState.Idle));
        }
        Assert.False(WebEngine.AcceptsRemote("pause", false, WebDeckState.Ended));
        Assert.False(WebEngine.AcceptsRemote("pause", false, WebDeckState.Loading));
    }

    [Fact]
    public void IlSuonaDiUnaPiastraCheCaricaNonEUnTasto()
    {
        Assert.False(WebEngine.AcceptsRemote("play", true, WebDeckState.Loading));
        Assert.False(WebEngine.AcceptsRemote("play", false, WebDeckState.Loading));
        Assert.True(WebEngine.AcceptsRemote("pause", true, WebDeckState.Loading));
    }

    [Fact]
    public void UnaPaginaColSuoBranoPassa()
    {
        foreach (var state in ConBrano)
            foreach (var active in new[] { false, true })
            {
                Assert.True(WebEngine.AcceptsRemote("pause", active, state));
                Assert.True(WebEngine.AcceptsRemote("play", active, state));
            }
        Assert.True(WebEngine.AcceptsRemote("play", true, WebDeckState.Ended));
    }

    [Fact]
    public void AvantiIndietroESaltiValgonoDaQualunquePiastra()
    {
        foreach (var command in new[] { "next", "previous", "seek:30", "skip:-10" })
            foreach (var state in new[] { WebDeckState.Idle, WebDeckState.Loading, WebDeckState.Ended, WebDeckState.Playing })
                Assert.True(WebEngine.AcceptsRemote(command, false, state));
    }
}
