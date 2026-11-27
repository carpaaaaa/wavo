import PlayerCore
import PlayerWeb

// Il lettore web sa già fare tutto quello che chiede una sorgente: qui lo si dice al compilatore,
// così sta in fila con le altre davanti al risolutore.
extension YouTubeMusicSource: @retroactive PlaybackSource {}
