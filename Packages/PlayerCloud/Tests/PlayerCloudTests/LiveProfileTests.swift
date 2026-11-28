import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud
import PlayerModels

/// Il profilo vivo: stato scritto che scade, nota veloce, cosa ascolta un amico e la stanza che ospita.
/// Le fixture `*_live` sono risposte vere di un server locale.
@Suite struct LiveProfileTests {
    private struct UserEnvelope<U: Decodable>: Decodable { var user: U }
    private let http = FakeTransport()

    private func last() throws -> URLRequest { try #require(http.last) }

    // MARK: Lettura

    @Test func profiloDiUnAmicoPortaAscoltoStanzaNotaEStato() throws {
        let user = try decodeFixture("user_public_live", as: UserEnvelope<PublicUser>.self).user
        #expect(user.relation == .friend)
        let playing = try #require(user.nowPlaying)
        #expect(playing.track.key == "isrc:TEST00000002")
        #expect(playing.playing)
        #expect(playing.positionMs == 42_000)
        #expect(playing.context == PresenceContext(kind: .playlist, id: "pl-1", name: "Morning"))
        #expect(user.jam == JamHint(code: "F3N5HN"))
        #expect(user.note?.text == "slow records only today")
        #expect(user.note?.expiresAt?.milliseconds == (user.note?.createdAt?.milliseconds ?? 0) + 24 * 3600 * 1000)
        #expect(user.status?.emoji == "🎧")

        // Fa il giro completo (l'app lo conserva fra un avvio e l'altro).
        let again = try JSONDecoder().decode(PublicUser.self, from: JSONEncoder().encode(user))
        #expect(again == user)
    }

    @Test func chiNonEAmicoNonVedeNientediVivo() throws {
        let user = try decodeFixture("user_public_stranger", as: UserEnvelope<PublicUser>.self).user
        #expect(user.nowPlaying == nil)
        #expect(user.jam == nil)
        #expect(user.note == nil)
        // Lo stato scritto invece è pubblico.
        #expect(user.status?.text == "headphones on")
    }

    @Test func unServerDiPrimaNonMandaNienteEPaginaVecchiaSiLegge() throws {
        // user_public non ha né nota né ascolto né stanza: tutto resta nullo, niente cade.
        let user = try decodeFixture("user_public", as: UserEnvelope<PublicUser>.self).user
        #expect(user.nowPlaying == nil && user.jam == nil && user.note == nil)
        let friends = try decodeFixture("friends", as: FriendsOverview.self).friends
        #expect(friends.allSatisfy { $0.status == nil && $0.note == nil })
        let entries = try decodeFixture("activity", as: ItemList<ActivityEntry>.self).items
        #expect(entries.allSatisfy { $0.status == nil && $0.note == nil })
    }

    @Test func ilMioProfiloPortaLaNota() throws {
        let me = try decodeFixture("me_live", as: Me.self).user
        #expect(me.note?.text == "slow records only today")
        let again = try JSONDecoder().decode(PrivateUser.self, from: JSONEncoder().encode(me))
        #expect(again == me)
    }

    @Test func gliAmiciPortanoStatoENota() throws {
        let overview = try decodeFixture("friends_live", as: FriendsOverview.self)
        let friend = try #require(overview.friends.first)
        #expect(friend.status == ProfileStatus(emoji: "🎧", text: "headphones on", expiresAt: friend.status?.expiresAt))
        #expect(friend.note?.text == "slow records only today")
        // Il nome dell'utente compatto si legge ancora attraverso l'amico.
        #expect(friend.handle.hasPrefix("ada"))
        let again = try JSONDecoder().decode(Friend.self, from: JSONEncoder().encode(friend))
        #expect(again == friend)
    }

    @Test func gliAscoltiPortanoStatoENotaEUnAscoltoEUnProfiloSullaStessaStrada() throws {
        let entry = try #require(try decodeFixture("activity_live", as: ItemList<ActivityEntry>.self).items.first)
        #expect(entry.status?.text == "headphones on")
        #expect(entry.note?.text == "slow records only today")
        let playing = entry.nowPlaying
        #expect(playing.track == entry.track && playing.positionMs == entry.positionMs && playing.updatedAt == entry.updatedAt)
        let later = entry.updatedAt.date.addingTimeInterval(10)
        #expect(playing.estimatedPositionMs(at: later) == entry.estimatedPositionMs(at: later))
    }

    // MARK: Posizione e scadenze

    @Test func laPosizioneAvanzaSoloSeSuonaENonOltreLaFine() {
        let sent = ServerTime(milliseconds: 1_800_000_000_000)
        func at(_ seconds: Double) -> Date { sent.date.addingTimeInterval(seconds) }
        var playing = NowPlaying(track: track(1, durationMs: 180_000), playing: true, positionMs: 42_000, updatedAt: sent)
        #expect(playing.estimatedPositionMs(at: at(0)) == 42_000)
        #expect(playing.estimatedPositionMs(at: at(10)) == 52_000)
        // Mai prima dell'istante della misura (un orologio sfasato non porta indietro).
        #expect(playing.estimatedPositionMs(at: at(-30)) == 42_000)
        // In fondo si ferma, e lo dice.
        #expect(playing.estimatedPositionMs(at: at(500)) == 180_000)
        #expect(!playing.hasReachedEnd(at: at(10)))
        #expect(playing.hasReachedEnd(at: at(500)))
        // In pausa resta dov'era.
        playing.playing = false
        #expect(playing.estimatedPositionMs(at: at(500)) == 42_000)
        #expect(!playing.hasReachedEnd(at: at(500)))
        // Senza durata si va avanti e basta.
        let open = NowPlaying(track: track(2, durationMs: nil), playing: true, positionMs: 1_000, updatedAt: sent)
        #expect(open.estimatedPositionMs(at: at(5)) == 6_000)
        #expect(!open.hasReachedEnd(at: at(5000)))
    }

    @Test func statoENotaScaduti() {
        let t = ServerTime(milliseconds: 1_800_000_000_000)
        let now = t.date
        #expect(ProfileStatus(text: "per sempre").isActive(at: now))
        #expect(ProfileStatus(text: "ancora", expiresAt: ServerTime(milliseconds: t.milliseconds + 1)).isActive(at: now))
        #expect(!ProfileStatus(text: "finito", expiresAt: t).isActive(at: now), "alla scadenza non c'è più")
        #expect(ProfileStatus(text: "finito", expiresAt: t).ifActive(at: now) == nil)
        #expect(ProfileNote(text: "ciao", expiresAt: ServerTime(milliseconds: t.milliseconds + 1)).isActive(at: now))
        #expect(!ProfileNote(text: "ciao", expiresAt: t).isActive(at: now))
        #expect(!ProfileNote(text: "", expiresAt: nil).isActive(at: now), "una nota vuota non c'è")
        #expect(ProfileNote(text: "ciao").ifActive(at: now) != nil)
        #expect(ProfileNote.maxCharacters == 60 && ProfileStatus.maxTextCharacters == 60)
    }

    @Test func dopoQuantoScadeUnoStato() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Rome"))
        // Sabato 28 novembre 2026, 15:30 a Roma (14:30 UTC).
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-28T14:30:00Z"))
        #expect(StatusDuration.never.expiresAt(from: now, calendar: calendar) == nil)
        #expect(StatusDuration.hour.expiresAt(from: now, calendar: calendar) == ServerTime(now.addingTimeInterval(3600)))
        #expect(StatusDuration.week.expiresAt(from: now, calendar: calendar) == ServerTime(now.addingTimeInterval(7 * 86_400)))
        // «Oggi» finisce alla mezzanotte di Roma (23:00 UTC), non a quella UTC.
        let midnight = try #require(ISO8601DateFormatter().date(from: "2026-11-28T23:00:00Z"))
        #expect(StatusDuration.today.expiresAt(from: now, calendar: calendar) == ServerTime(midnight))
        // A mezzanotte meno un minuto «oggi» dura un minuto, mai niente.
        let late = try #require(ISO8601DateFormatter().date(from: "2026-11-28T22:59:00Z"))
        #expect(StatusDuration.today.expiresAt(from: late, calendar: calendar) == ServerTime(midnight))

        // La scelta che somiglia di più a una scadenza già in corso.
        func closest(_ expires: ServerTime?) -> StatusDuration { StatusDuration.closest(to: expires, now: now, calendar: calendar) }
        #expect(closest(nil) == .never)
        #expect(closest(ServerTime(now.addingTimeInterval(1800))) == .hour)
        #expect(closest(ServerTime(now.addingTimeInterval(3 * 3600))) == .today)
        #expect(closest(ServerTime(now.addingTimeInterval(2 * 86_400))) == .week)
    }

    // MARK: Richieste

    @Test func laNotaPartePerSolaEMaiConUnSalvataggioQualunque() throws {
        // Un profilo salvato senza toccare la nota non la manda (altrimenti ripartirebbero le 24 ore).
        #expect(String(decoding: try Coding.encoder().encode(ProfilePatch(bio: "nuova")), as: UTF8.self) == #"{"bio":"nuova"}"#)
        var patch = ProfilePatch()
        patch.note = .set("solo dischi lenti")
        #expect(String(decoding: try Coding.encoder().encode(patch), as: UTF8.self) == #"{"note":{"text":"solo dischi lenti"}}"#)
        patch.note = .clear
        #expect(String(decoding: try Coding.encoder().encode(patch), as: UTF8.self) == #"{"note":null}"#)
    }

    @Test func scrivereLaNotaESvuotarla() async throws {
        try http.on("PATCH", "/v1/me", fixture: "me_live")
        let client = makeClient(http, token: testToken)
        let me = try await client.setNote("  oggi solo dischi lenti \n")
        #expect(me.user.note?.text == "slow records only today")
        #expect(try last().httpMethod == "PATCH")
        #expect(try body(last()) == .object(["note": .object(["text": .string("oggi solo dischi lenti")])]))

        try await client.setNote(nil)
        #expect(try body(last()) == .object(["note": .null]))
        try await client.setNote("   ")
        #expect(try body(last()) == .object(["note": .null]), "solo spazi: la nota si toglie")
    }

    @Test func scrivereLoStatoESvuotarlo() async throws {
        try http.on("PATCH", "/v1/me", fixture: "me_live")
        let client = makeClient(http, token: testToken)
        let expires = ServerTime(milliseconds: 1_800_000_000_000)
        try await client.setStatus(ProfileStatus(emoji: "☕", text: "caffè", expiresAt: expires))
        #expect(try body(last()) == .object(["status": .object(["emoji": .string("☕"), "text": .string("caffè"), "expires_at": .number(1_800_000_000_000)])]))
        try await client.setStatus(nil)
        #expect(try body(last()) == .object(["status": .null]))
    }
}
