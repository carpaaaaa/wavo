// La musica di una stanza pubblica, in breve, per i consigliati di GET /v1/jams (src/jams.js): gli artisti del brano in
// corso e di quelli che vengono dopo, contati, e gli album da cui vengono. Il server li conta e basta: non li confronta
// con i gusti di nessuno. Lo fa il client, con la sintesi dei gusti che tiene sul suo dispositivo, per mettere prima le
// stanze con la musica più vicina alla sua (src/taste.js ha la stessa regola).
//
// Le istantanee dei brani non hanno generi: gli album servono a un client che li vuole cercare nel suo catalogo.
// Lo chiama il Durable Object di ogni stanza (src/room.js, /info) sulla sua coda.

// Quanti brani si guardano: quello in corso e i successivi, fino a 12 in tutto.
export const MUSIC_TRACKS = 12;
export const MUSIC_ARTISTS = 10;
export const MUSIC_ALBUMS = 6;
const NAME_MAX = 80;
const ALBUM_ID_MAX = 64;

export const emptyMusic = () => ({ artists: [], album_ids: [] });

// Per riconoscere lo stesso artista scritto in due modi: minuscolo, senza accenti, spazi uniti (come src/taste.js).
const fold = (name) => name.normalize('NFKD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/\s+/g, ' ').trim();

/**
 * `queue`: gli elementi della coda ({ track }), `currentId`: l'id di quello in corso (o fermo), nullo se non è partito
 * niente. Si parte da quello in corso (dall'inizio se non c'è) e si guardano i 12 brani da lì in avanti: di ognuno il
 * primo artista. Risponde { artists: [{ name, tracks }], album_ids }: gli artisti dal più presente (a pari numero quello
 * che arriva prima), al massimo 10, col nome come lo scrive il primo brano; gli id degli album, al massimo 6, in ordine.
 */
export function roomMusic(queue, currentId) {
  if (!Array.isArray(queue) || !queue.length) return emptyMusic();
  const start = Math.max(0, queue.findIndex((item) => item?.id === currentId));
  const artists = new Map();
  const albums = [];
  queue.slice(start, start + MUSIC_TRACKS).forEach((item, order) => {
    const track = item?.track;
    const name = typeof track?.artists?.[0]?.name === 'string' ? track.artists[0].name.trim().slice(0, NAME_MAX) : '';
    const key = name ? fold(name) : '';
    if (key) {
      const seen = artists.get(key);
      if (seen) seen.tracks += 1;
      else artists.set(key, { name, tracks: 1, order });
    }
    const album = track?.album?.id;
    if (typeof album === 'string' && album && album.length <= ALBUM_ID_MAX && !albums.includes(album) && albums.length < MUSIC_ALBUMS) {
      albums.push(album);
    }
  });
  const list = [...artists.values()]
    .sort((a, b) => b.tracks - a.tracks || a.order - b.order)
    .slice(0, MUSIC_ARTISTS)
    .map(({ name, tracks }) => ({ name, tracks }));
  return { artists: list, album_ids: albums };
}
