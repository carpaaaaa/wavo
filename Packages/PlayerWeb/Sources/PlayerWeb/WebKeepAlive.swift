#if os(iOS)
import AVFoundation
import Foundation

/// Tiene viva l'app su iPhone mentre la pagina suona. Il brano suona in un processo di WebKit, non nell'app: per iOS
/// l'app non sta suonando niente e la sospende un secondo dopo il secondo piano, pagina compresa (provato l'11 dic 2026).
/// Un secondo di silenzio vero in giro continuo, con la sessione mescolabile: senza `.mixWithOthers` WebKit, quando fa
/// partire il brano, interrompe questo suono e in secondo piano non riparte più.
@MainActor
public final class WebKeepAlive {
    public static let shared = WebKeepAlive()

    /// Chi lo chiede: il lettore web e il motore dei file hanno ognuno il suo stato, e uno che si ferma non deve
    /// spegnere il silenzio sotto l'altro che suona.
    public enum Motore: Sendable { case web, file }

    private var player: AVAudioPlayer?
    /// Chi carica o suona adesso (fra `start` e `stopSoon`). Dopo una telefonata il silenzio riparte solo se c'è
    /// qualcuno, o finché dura l'attesa dopo la pausa.
    private var wanted: Set<Motore> = []
    private var stopTask: Task<Void, Never>?
    private var observer: NSObjectProtocol?

    /// Quanto resta acceso dopo una pausa: chi riprende dal blocco schermo trova ancora la pagina sveglia.
    static let pauseGrace: TimeInterval = 10 * 60

    /// Anche il motore dei file lo chiama: su iPhone la sessione audio è una sola, e senza `.playback` il suono si
    /// ferma in secondo piano e con il tasto del silenzio.
    public func start(_ motore: Motore = .web) {
        wanted.insert(motore)
        stopTask?.cancel(); stopTask = nil
        if player?.isPlaying == true { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        if player == nil {
            player = try? AVAudioPlayer(data: Self.silence())
            // campioni a zero a volume pieno, come nella prova: a volume zero iOS potrebbe non contarlo come suono
            player?.numberOfLoops = -1
        }
        player?.play()
        if observer == nil {
            // una telefonata o un'altra app che prende l'audio: alla fine dell'interruzione il silenzio riparte
            observer = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let ended = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue
                MainActor.assumeIsolated {
                    guard ended, let self, self.player != nil, !self.wanted.isEmpty || self.stopTask != nil else { return }
                    try? AVAudioSession.sharedInstance().setActive(true)
                    self.player?.play()
                }
            }
        }
    }

    /// Si spegne dopo `pauseGrace`, a meno che nel frattempo la musica riparta.
    public func stopSoon(_ motore: Motore = .web) {
        wanted.remove(motore)
        // anche col silenzio già fermo (un'interruzione l'ha zittito): se l'interruzione finisce, riparte e poi si spegne
        guard wanted.isEmpty, player != nil, stopTask == nil else { return }
        stopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.pauseGrace))
            guard !Task.isCancelled else { return }
            self?.player?.stop()
            self?.stopTask = nil
        }
    }

    /// Un secondo di campioni a zero, come WAV mono a 16 bit.
    nonisolated static func silence() -> Data {
        let samples = 44_100, bytes = samples * 2
        var data = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + bytes)); data.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(44_100); u32(88_200); u16(2); u16(16)
        data.append(contentsOf: Array("data".utf8)); u32(UInt32(bytes)); data.append(Data(count: bytes))
        return data
    }
}
#endif
