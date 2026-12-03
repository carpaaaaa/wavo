import Testing
@testable import PlayerWeb

/// I comandi che le pagine girano all'app (vedi `WebEngine.acceptsRemote`). La stessa tabella è in
/// apps/windows/tests/PlayerWeb.Tests/RemoteTests.cs: le due devono restare uguali.
@Suite struct RemoteTests {
    /// Il caso del registro di carpa: a ogni cambio brano la piastra appena spenta riceve due «pausa» da WebKit.
    @Test func laPausaDaUnaPiastraSpentaNonFermaLaMusica() {
        for active in [false, true] {
            #expect(!WebEngine.acceptsRemote(.pause, isActive: active, state: .idle))
            #expect(!WebEngine.acceptsRemote(.play, isActive: active, state: .idle))
        }
        #expect(!WebEngine.acceptsRemote(.pause, isActive: false, state: .ended))
        #expect(!WebEngine.acceptsRemote(.pause, isActive: false, state: .loading))
    }

    @Test func ilSuonaDiUnaPiastraCheCaricaNonEUnTasto() {
        // riprende il media per caricare e la pagina riceve «suona»: con l'app in pausa la faceva ripartire
        #expect(!WebEngine.acceptsRemote(.play, isActive: true, state: .loading))
        #expect(!WebEngine.acceptsRemote(.play, isActive: false, state: .loading))
        // la pausa sulla piastra che suona, mentre carica, è di chi ascolta
        #expect(WebEngine.acceptsRemote(.pause, isActive: true, state: .loading))
    }

    @Test func unaPaginaColSuoBranoPassa() {
        for state in [WebDeckState.playing, .paused, .buffering, .adPlaying] {
            for active in [false, true] {
                #expect(WebEngine.acceptsRemote(.pause, isActive: active, state: state))
                #expect(WebEngine.acceptsRemote(.play, isActive: active, state: state))
            }
        }
        // finito senza un brano dopo: «suona» sulla piastra che suonava è di chi ascolta
        #expect(WebEngine.acceptsRemote(.play, isActive: true, state: .ended))
    }

    @Test func avantiIndietroESaltiValgonoDaQualunquePiastra() {
        for command in [WebRemoteCommand.next, .previous, .seek(30), .skip(-10)] {
            for state in [WebDeckState.idle, .loading, .ended, .playing] {
                #expect(WebEngine.acceptsRemote(command, isActive: false, state: state))
            }
        }
    }
}
