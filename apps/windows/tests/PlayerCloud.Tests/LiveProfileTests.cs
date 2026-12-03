// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/LiveProfileTests.swift, la parte che legge.
// Il profilo vivo: stato scritto che scade, nota veloce, cosa ascolta un amico e la stanza che ospita.
// Le fixture `*_live` sono risposte vere di un server locale.
// Non tradotte: dopoQuantoScadeUnoStato (StatusDuration non c'è ancora su Windows) e le tre prove delle richieste
// (laNotaPartePerSola, scrivereLaNotaESvuotarla, scrivereLoStatoESvuotarlo): ProfilePatch e ApiClient non sanno ancora
// scrivere la nota e lo stato.
using System.Text.Json.Serialization;
using PlayerModels;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

public sealed class LiveProfileTests
{
    sealed record UserEnvelope<U>
    {
        [JsonPropertyName("user")] public required U User { get; init; }
    }

    // Lettura

    [Fact]
    public void ProfiloDiUnAmicoPortaAscoltoStanzaNotaEStato()
    {
        var user = DecodeFixture<UserEnvelope<PublicUser>>("user_public_live").User;
        Assert.Equal(Relation.Friend, user.Relation);
        var playing = Assert.IsType<NowPlaying>(user.NowPlaying);
        Assert.Equal("isrc:TEST00000002", playing.Track.Key);
        Assert.True(playing.Playing);
        Assert.Equal(42_000, playing.PositionMs);
        Assert.Equal(new PresenceContext(ContextKind.Playlist, "pl-1", "Morning"), playing.Context);
        Assert.Equal(new JamHint("F3N5HN"), user.Jam);
        Assert.Equal("slow records only today", user.Note?.Text);
        Assert.Equal((user.Note?.CreatedAt?.Milliseconds ?? 0) + 24 * 3600 * 1000, user.Note?.ExpiresAt?.Milliseconds);
        Assert.Equal("🎧", user.Status?.Emoji);

        // Fa il giro completo (l'app lo conserva fra un avvio e l'altro).
        var again = Decode<PublicUser>(Encode(user));
        Assert.Equal(user, again);
    }

    [Fact]
    public void ChiNonEAmicoNonVedeNienteDiVivo()
    {
        var user = DecodeFixture<UserEnvelope<PublicUser>>("user_public_stranger").User;
        Assert.Null(user.NowPlaying);
        Assert.Null(user.Jam);
        Assert.Null(user.Note);
        // Lo stato scritto invece è pubblico.
        Assert.Equal("headphones on", user.Status?.Text);
    }

    [Fact]
    public void UnServerDiPrimaNonMandaNienteEPaginaVecchiaSiLegge()
    {
        // user_public non ha né nota né ascolto né stanza: tutto resta nullo, niente cade.
        var user = DecodeFixture<UserEnvelope<PublicUser>>("user_public").User;
        Assert.True(user.NowPlaying is null && user.Jam is null && user.Note is null);
        var friends = DecodeFixture<FriendsOverview>("friends").Friends;
        Assert.All(friends, f => Assert.True(f.Status is null && f.Note is null));
        var entries = DecodeFixture<ItemList<ActivityEntry>>("activity").Items;
        Assert.All(entries, e => Assert.True(e.Status is null && e.Note is null));
    }

    [Fact]
    public void IlMioProfiloPortaLaNota()
    {
        var me = DecodeFixture<Me>("me_live").User;
        Assert.Equal("slow records only today", me.Note?.Text);
        var again = Decode<PrivateUser>(Encode(me));
        Assert.Equal(me, again);
    }

    [Fact]
    public void GliAmiciPortanoStatoENota()
    {
        var overview = DecodeFixture<FriendsOverview>("friends_live");
        var friend = Assert.IsType<Friend>(overview.Friends.FirstOrDefault());
        Assert.Equal(new ProfileStatus("🎧", "headphones on", friend.Status?.ExpiresAt), friend.Status);
        Assert.Equal("slow records only today", friend.Note?.Text);
        // Il nome dell'utente compatto si legge ancora attraverso l'amico.
        Assert.StartsWith("ada", friend.Handle);
        Assert.Equal(friend, Decode<Friend>(Encode(friend)));
    }

    [Fact]
    public void GliAscoltiPortanoStatoENotaEUnAscoltoEUnProfiloSullaStessaStrada()
    {
        var entry = Assert.IsType<ActivityEntry>(DecodeFixture<ItemList<ActivityEntry>>("activity_live").Items.FirstOrDefault());
        Assert.Equal("headphones on", entry.Status?.Text);
        Assert.Equal("slow records only today", entry.Note?.Text);
        var playing = entry.NowPlaying;
        Assert.True(playing.Track == entry.Track && playing.PositionMs == entry.PositionMs && playing.UpdatedAt == entry.UpdatedAt);
        var later = entry.UpdatedAt.Date.AddSeconds(10);
        Assert.Equal(entry.EstimatedPositionMs(later), playing.EstimatedPositionMs(later));
    }

    // Posizione e scadenze

    [Fact]
    public void LaPosizioneAvanzaSoloSeSuonaENonOltreLaFine()
    {
        var sent = new ServerTime(1_800_000_000_000);
        DateTimeOffset At(double seconds) => sent.Date.AddSeconds(seconds);
        var playing = new NowPlaying { Track = MakeTrack(1, durationMs: 180_000), Playing = true, PositionMs = 42_000, UpdatedAt = sent };
        Assert.Equal(42_000, playing.EstimatedPositionMs(At(0)));
        Assert.Equal(52_000, playing.EstimatedPositionMs(At(10)));
        // Mai prima dell'istante della misura (un orologio sfasato non porta indietro).
        Assert.Equal(42_000, playing.EstimatedPositionMs(At(-30)));
        // In fondo si ferma, e lo dice.
        Assert.Equal(180_000, playing.EstimatedPositionMs(At(500)));
        Assert.False(playing.HasReachedEnd(At(10)));
        Assert.True(playing.HasReachedEnd(At(500)));
        // In pausa resta dov'era.
        playing = playing with { Playing = false };
        Assert.Equal(42_000, playing.EstimatedPositionMs(At(500)));
        Assert.False(playing.HasReachedEnd(At(500)));
        // Senza durata si va avanti e basta.
        var open = new NowPlaying { Track = MakeTrack(2, durationMs: null), Playing = true, PositionMs = 1_000, UpdatedAt = sent };
        Assert.Equal(6_000, open.EstimatedPositionMs(At(5)));
        Assert.False(open.HasReachedEnd(At(5000)));
    }

    [Fact]
    public void StatoENotaScaduti()
    {
        var t = new ServerTime(1_800_000_000_000);
        var now = t.Date;
        Assert.True(new ProfileStatus(Text: "per sempre").IsActive(now));
        Assert.True(new ProfileStatus(Text: "ancora", ExpiresAt: new ServerTime(t.Milliseconds + 1)).IsActive(now));
        Assert.False(new ProfileStatus(Text: "finito", ExpiresAt: t).IsActive(now)); // alla scadenza non c'è più
        Assert.Null(new ProfileStatus(Text: "finito", ExpiresAt: t).IfActive(now));
        Assert.True(new ProfileNote("ciao", new ServerTime(t.Milliseconds + 1)).IsActive(now));
        Assert.False(new ProfileNote("ciao", t).IsActive(now));
        Assert.False(new ProfileNote("", null).IsActive(now)); // una nota vuota non c'è
        Assert.NotNull(new ProfileNote("ciao").IfActive(now));
        Assert.True(ProfileNote.MaxCharacters == 60 && ProfileStatus.MaxTextCharacters == 60);
    }

    [Fact]
    public void UnAscoltoScrittoMaleOppureVuotoNonFaCadereIlProfilo()
    {
        // In più rispetto al Swift: i campi facoltativi mancanti valgono il loro vuoto, come con decodeIfPresent.
        var user = Decode<PublicUser>("""
            {"id":"u1","handle":"ada","display_name":"Ada","created_at":1795874624754,
             "now_playing":{"track":{"key":"isrc:TEST00000002","title":"A track"},"updated_at":1795874624800},
             "jam":null,"note":{"expires_at":1795961024791}}
            """);
        var playing = Assert.IsType<NowPlaying>(user.NowPlaying);
        Assert.False(playing.Playing);
        Assert.Equal(0, playing.PositionMs);
        Assert.Null(playing.Context);
        Assert.Null(user.Jam);
        Assert.Equal("", user.Note?.Text);
        Assert.False(user.Note?.IsActive());
    }
}
