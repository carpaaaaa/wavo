import Foundation
import PlayerModels
import PlayerCore

// I nomi: come si piegano, come si confrontano due brani, come nasce la chiave di un brano, quando due brani sono la
// stessa canzone.

/// Stringhe varie: accenti, lettere a tutta larghezza, segni usati come lettere, code innocue e parole di versione.
let stringhe: [String] = [
    "Get Lucky (feat. Pharrell Williams)", "Get Lucky (Radio Edit)", "Bohemian Rhapsody - Remastered 2011",
    "Song Title - 2011 Remaster", "Smells Like Teen Spirit [Deluxe Edition]", "Blinding Lights (Live)",
    "Blinding Lights - Live at Wembley", "Levitating (feat. DaBaby) [Remix]", "Shape of You ft. Stormzy",
    "Song featuring Someone Else", "Creep (Acoustic)", "Old Town Road (Remix) [feat. Billy Ray Cyrus]",
    "Heat Waves (Sped Up)", "Heat Waves (Slowed)", "Night Drive (Instrumental)", "Track (Mono)", "Track - Stereo Mix",
    "Track (Original Mix)", "Track - Single Version", "Track (Explicit)", "Track [Bonus Track]", "Track (with Friend)",
    "Café del Mar", "Beyoncé", "Sigur Rós", "Mötley Crüe", "Ça plane pour moi", "Señorita",
    "Ke$ha", "Kesha", "P!nk", "Pink", "A$AP Rocky", "$uicideboy$", "Ty Dolla $ign", "Panic! At The Disco", "!!!",
    "e@sy", "@home", "AC/DC", "Ｈｅｌｌｏ Ｗｏｒｌｄ", "ＡＢＣ１２３", "ｶﾀｶﾅ", "カタカナ", "がっこう", "ﬁnale", "Straße", "Øresund",
    "Łódź", "İstanbul", "ıslak", "Йошкар-Ола", "Привет мир", "blink-182", "blink182", "blink 182", "Lil Nas X",
    "Florence and the Machine", "Tyler, The Creator", "Simon & Garfunkel", "Calvin Harris feat. Dua Lipa",
    "Calvin Harris x Dua Lipa", "Daft Punk, Pharrell Williams", "Eros Ramazzotti e Tina Turner", "Earth, Wind & Fire",
    "Hall + Oates", "Silk Sonic; Bruno Mars", "Artist A / Artist B", "Artist ft Other", "Mumford & Sons with Friends",
    "(I Can't Get No) Satisfaction", "Song (Live) - Remastered", "Extended Play (Extended)", "Unplugged in New York",
    "Demo Tape (Demo)", "Karaoke Night (Karaoke Version)", "Cover Me (Cover)", "Song (Reprise)", "Song - Edit",
    "  spaced   out  ", "", "Mr. Brightside", "don't stop me now", "4:44", "1999", "Song\u{2014}Live", "Song \u{2013} Edit",
]

func normalizzazione() -> J {
    let casi: [J] = stringhe.map { s in
        ["input": .s(s), "key": .s(Normalize.key(s)), "fold": .s(Normalize.fold(s)), "tokens": j(Normalize.tokens(s)),
         "firstArtist": .s(Normalize.firstArtist(s)), "versionFlags": j(Normalize.versionFlags(s)),
         "cleanTitle": .s(Normalize.cleanTitle(s))]
    }
    return ["header": intestazione("PlayerModels.Normalize: key, fold, tokens, firstArtist, versionFlags (sorted), cleanTitle",
                                   tolleranza: "exact string equality"),
            "versionWords": j(Normalize.versionWords), "cases": .a(casi)]
}

// MARK: Confronto fra brani

private func candidato(_ c: TrackMatcher.Candidate) -> J {
    ["title": .s(c.title), "artist": .s(c.artist), "album": j(c.album), "durationMs": j(c.durationMs), "isrc": j(c.isrc)]
}

private typealias C = TrackMatcher.Candidate

func confronto() -> J {
    let base = C(title: "Luce bianca", artist: "Le Onde", album: "Tetti", durationMs: 200_000)
    var coppie: [(String, C, C)] = [
        ("identical", base, base),
        ("same ISRC, different text", C(title: "Luce bianca", artist: "Le Onde", isrc: "ITABC2400001"),
         C(title: "Something else", artist: "Nobody", isrc: "itabc2400001")),
        ("ISRC shorter than 12 is ignored", C(title: "Luce bianca", artist: "Le Onde", durationMs: 200_000, isrc: "ITABC24"),
         C(title: "Another song", artist: "Le Onde", durationMs: 200_000, isrc: "ITABC24")),
        ("different ISRC, same text", C(title: "Luce bianca", artist: "Le Onde", durationMs: 200_000, isrc: "ITABC2400001"),
         C(title: "Luce bianca", artist: "Le Onde", durationMs: 200_000, isrc: "ITABC2400002")),
        ("album differs", base, C(title: "Luce bianca", artist: "Le Onde", album: "Altro", durationMs: 200_000)),
        ("no album on one side", base, C(title: "Luce bianca", artist: "Le Onde", durationMs: 200_000)),
        ("duration unknown on one side", base, C(title: "Luce bianca", artist: "Le Onde", album: "Tetti")),
        ("duration zero", base, C(title: "Luce bianca", artist: "Le Onde", album: "Tetti", durationMs: 0)),
        ("feat in title", C(title: "Get Lucky (feat. Pharrell Williams)", artist: "Daft Punk", durationMs: 248_000),
         C(title: "Get Lucky", artist: "Daft Punk", durationMs: 248_000)),
        ("radio edit against plain", C(title: "Get Lucky (Radio Edit)", artist: "Daft Punk", durationMs: 248_000),
         C(title: "Get Lucky", artist: "Daft Punk", durationMs: 248_000)),
        ("live against studio", C(title: "Blinding Lights (Live)", artist: "The Weeknd", durationMs: 200_000),
         C(title: "Blinding Lights", artist: "The Weeknd", durationMs: 200_000)),
        ("remix on both sides", C(title: "Song (Remix)", artist: "Artist", durationMs: 200_000),
         C(title: "Song - Remix", artist: "Artist", durationMs: 200_000)),
        ("sped up against slowed", C(title: "Heat Waves (Sped Up)", artist: "Glass Animals", durationMs: 180_000),
         C(title: "Heat Waves (Slowed)", artist: "Glass Animals", durationMs: 180_000)),
        ("artist written joined", C(title: "All The Small Things", artist: "blink182", durationMs: 168_000),
         C(title: "All The Small Things", artist: "blink 182", durationMs: 168_000)),
        ("artist with feat", C(title: "One Kiss", artist: "Calvin Harris feat. Dua Lipa", durationMs: 214_000),
         C(title: "One Kiss", artist: "Calvin Harris", durationMs: 214_000)),
        ("stage name letters", C(title: "Tik Tok", artist: "Ke$ha", durationMs: 200_000),
         C(title: "Tik Tok", artist: "Kesha", durationMs: 200_000)),
        ("stage name letters 2", C(title: "So What", artist: "P!nk", durationMs: 215_000),
         C(title: "So What", artist: "Pink", durationMs: 215_000)),
        ("accents", C(title: "Halo", artist: "Beyonce", durationMs: 261_000), C(title: "Halo", artist: "Beyoncé", durationMs: 261_000)),
        ("full width title", C(title: "Ｈｅｌｌｏ", artist: "Adele", durationMs: 295_000), C(title: "Hello", artist: "Adele", durationMs: 295_000)),
        ("title totally different", C(title: "Luce bianca", artist: "Le Onde", durationMs: 200_000),
         C(title: "Notte nera", artist: "Le Onde", durationMs: 200_000)),
        ("artist totally different", C(title: "Luce bianca", artist: "Le Onde", durationMs: 200_000),
         C(title: "Luce bianca", artist: "I Sassi", durationMs: 200_000)),
        ("partial title", C(title: "Luce bianca sopra i tetti", artist: "Le Onde", durationMs: 200_000),
         C(title: "Luce bianca", artist: "Le Onde", durationMs: 200_000)),
    ]
    // la durata: piena entro due secondi, zero oltre dieci
    for ms in [1_000, 2_000, 2_500, 6_000, 10_000, 11_000] {
        coppie.append(("duration differs by \(ms) ms", C(title: "Luce bianca", artist: "Le Onde", durationMs: 200_000),
                       C(title: "Luce bianca", artist: "Le Onde", durationMs: 200_000 + ms)))
    }
    let casi: [J] = coppie.map { nome, a, b in
        let verdetto: String
        switch TrackMatcher.verdict(a, b) { case .same: verdetto = "same"; case .maybe: verdetto = "maybe"; case .different: verdetto = "different" }
        return ["name": .s(nome), "a": candidato(a), "b": candidato(b), "score": .d(TrackMatcher.score(a, b)), "verdict": .s(verdetto)]
    }

    let voluto = C(title: "Luce bianca", artist: "Le Onde", album: "Tetti", durationMs: 200_000)
    let elenchi: [(String, C, [C])] = [
        ("picks the closest", voluto, [C(title: "Luce bianca (Live)", artist: "Le Onde", durationMs: 230_000),
                                       C(title: "Luce bianca", artist: "Le Onde", durationMs: 207_000),
                                       C(title: "Luce bianca", artist: "Le Onde", album: "Tetti", durationMs: 200_500),
                                       C(title: "Luce", artist: "Altri", durationMs: 200_000)]),
        ("first wins a tie", voluto, [C(title: "Luce bianca", artist: "Le Onde", durationMs: 201_000),
                                      C(title: "Luce bianca", artist: "Le Onde", durationMs: 199_000)]),
        ("none reaches the ask threshold", voluto, [C(title: "Notte nera", artist: "I Sassi", durationMs: 100_000),
                                                     C(title: "Luce bianca (Instrumental)", artist: "Karaoke Band", durationMs: 200_000)]),
        ("empty list", voluto, []),
    ]
    let migliori: [J] = elenchi.map { nome, voluto, lista in
        let indici = Array(lista.indices)
        let trovato = TrackMatcher.best(for: voluto, among: indici, as: { lista[$0] })
        return ["name": .s(nome), "wanted": candidato(voluto), "items": .a(lista.map(candidato)),
                "bestIndex": j(trovato?.item), "bestScore": j(trovato?.score)]
    }
    return ["header": intestazione("PlayerModels.TrackMatcher.score / verdict / best", tolleranza: "score: 1e-12 absolute; verdict and bestIndex exact"),
            "accept": .d(TrackMatcher.accept), "ask": .d(TrackMatcher.ask), "pairs": .a(casi), "best": .a(migliori)]
}

// MARK: Chiavi dei brani

func chiavi() -> J {
    let impronte: [(String, String, Int?)] = [
        ("Luce bianca", "Le Onde", 200_000), ("Luce bianca", "Le Onde", 201_999), ("Luce bianca", "Le Onde", 202_000),
        ("Luce bianca", "Le Onde", 203_999), ("Luce bianca", "Le Onde", nil), ("Luce bianca (feat. Altro)", "Le Onde", 200_000),
        ("LUCE BIANCA", "le onde", 200_000), ("Luce bianca", "Le Onde & I Sassi", 200_000), ("Café", "Beyoncé", 180_000),
        ("Tik Tok", "Ke$ha", 199_000), ("", "", nil), ("Song", "Artist", 999), ("Song", "Artist", -1_000), ("Song", "Artist", -3_000),
        ("Ｈｅｌｌｏ", "Ａｄｅｌｅ", 295_000), ("Привет", "Группа", 120_000),
    ]
    let hashed: [J] = impronte.map { t, a, d in
        ["title": .s(t), "artist": .s(a), "durationMs": j(d), "key": .s(TrackKey.hashed(title: t, artist: a, durationMs: d))]
    }
    let codici = ["usum71703861", "US-UM7-17-03861", " gbaye0601498 ", "ITABC2400001", "it.abc.24.00001"]
    let isrc: [J] = codici.map { ["input": .s($0), "key": .s(TrackKey.isrc($0))] }
    let migliori: [(String?, (String, String)?, String, String, Int?)] = [
        ("USUM71703861", ("dz", "3135556"), "Song", "Artist", 200_000),
        ("USUM7170386", ("dz", "3135556"), "Song", "Artist", 200_000),
        (nil, ("it", "1440857781"), "Song", "Artist", 200_000),
        (nil, nil, "Song", "Artist", 200_000),
        ("", nil, "Song", "Artist", nil),
    ]
    let best: [J] = migliori.map { codice, catalogo, t, a, d in
        ["isrc": j(codice), "provider": catalogo.map { ["prefix": .s($0.0), "id": .s($0.1)] } ?? .null, "title": .s(t), "artist": .s(a),
         "durationMs": j(d), "key": .s(TrackKey.best(isrc: codice, provider: catalogo.map { (prefix: $0.0, id: $0.1) }, title: t, artist: a, durationMs: d))]
    }
    return ["header": intestazione("PlayerModels.TrackKey: hashed (FNV-1a 64 of 'key(artist)|key(title)|seconds rounded down to 2'), isrc, best, provider",
                                   tolleranza: "exact string equality"),
            "hashed": .a(hashed), "isrc": .a(isrc), "best": .a(best),
            "provider": [["prefix": "dz", "id": "3135556", "key": .s(TrackKey.provider("dz", "3135556"))]]]
}

// MARK: La stessa canzone

func stessaCanzone() -> J {
    let coppie: [(String, String, String)] = [
        ("dz:1", "Get Lucky (feat. Pharrell Williams)", "Daft Punk"), ("dz:2", "Get Lucky - Radio Edit", "Daft Punk, Pharrell Williams"),
        ("dz:3", "(I Can't Get No) Satisfaction", "The Rolling Stones"), ("dz:4", "(I Can't Get No) Satisfaction (Live)", "The Rolling Stones"),
        ("dz:5", "Bohemian Rhapsody - Remastered 2011", "Queen"), ("dz:6", "Blinding Lights - Live at Wembley", "The Weeknd"),
        ("dz:7", "Song \u{2014} Live at Home", "Artist"), ("dz:8", "Song \u{2013} Edit", "Artist"), ("dz:9", "Song\u{2014}Live", "Artist"),
        ("dz:10", "Song [Deluxe]", "Artist & Friend"), ("dz:11", "Song (Live)", "Artist feat. Other"), ("dz:12", "Song - Live", "Artist"),
        ("dz:13", "!!!", "Band"), ("dz:14", "...", "Band"), ("dz:15", "(((", "Band"), ("dz:16", "Ｈｅｌｌｏ", "Ａｄｅｌｅ"),
        ("dz:17", "Tik Tok", "Ke$ha"), ("dz:18", "Song", ""), ("dz:19", "- Intro", "Artist"), ("dz:20", "Luce bianca (feat. X) - Live", "Le Onde"),
    ]
    let casi: [J] = coppie.map { chiave, titolo, artista in
        let brano = Track(key: chiave, title: titolo, artists: artista.isEmpty ? [] : [ArtistRef(name: artista)])
        return ["trackKey": .s(chiave), "title": .s(titolo), "artist": .s(artista), "baseTitle": .s(SongIdentity.baseTitle(titolo)),
                "keyFromStrings": .s(SongIdentity.key(title: titolo, artist: artista)), "keyFromTrack": .s(SongIdentity.key(brano)),
                "artistKey": .s(SongIdentity.artistKey(brano))]
    }
    return ["header": intestazione("PlayerCore.SongIdentity: baseTitle, key(title:artist:), key(track) (falls back to track.key when the folded base title is empty; artist = first ArtistRef), artistKey",
                                   tolleranza: "exact string equality"),
            "cases": .a(casi)]
}
